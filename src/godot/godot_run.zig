//! Run the Godot editor binary against a project: import, then a short run
//! that writes frames and a log into a `.gdignore`d capture folder.
//!
//! This is the loop the agent docs describe by hand (`godot --headless
//! --import --quit`, then `--write-movie ... --quit-after N --log-file ...`),
//! packaged so a client without a shell can run it and read one result:
//! the last frame, the log path, and the error lines pulled out of the log.

const std = @import("std");
const document = @import("text_format/document.zig");
const node_tree = @import("node_tree.zig");
const class_info = @import("class_info.zig");
const uid_cache = @import("uid_cache.zig");
const resource_uid = @import("resource_uid.zig");

/// The window Godot opens for a project with no `display/window/size`. A
/// smaller fallback ran such projects in a window the game never gets, and a
/// trial's bottom button bar was off-screen in every frame.
pub const default_resolution = "1152x648";

pub const Options = struct {
    project_root: []const u8,
    /// Godot binary; found when null (see `locateGodot`).
    godot: ?[]const u8 = null,
    /// Scene to run, res:// or project-relative; the main scene when null.
    scene: ?[]const u8 = null,
    frames: u32 = 60,
    /// Godot's own window size for a project that sets none.
    resolution: []const u8 = default_resolution,
    /// The project's `physics/common/physics_ticks_per_second`. Passed to
    /// Godot as `--fixed-fps`, which makes one main-loop iteration advance
    /// exactly one physics step, so `frames` counts the same thing whether
    /// it is read as a frame written, a physics frame, or a click's `@n`.
    /// Without it Godot paces physics off the wall clock while `--quit-after`
    /// counts iterations, and the two drift apart by whatever the machine
    /// happened to be doing.
    physics_fps: u32 = 60,
    /// Relative to the project root. The default sits under `.godot/`, which
    /// Godot never imports and projects already ignore.
    capture_dir: []const u8 = default_capture_dir,
    import: bool = true,
    /// Keep every frame; the default keeps only the last and drops the .wav.
    keep_frames: bool = false,
    /// No window and no frames, only the log. For machines without a display.
    headless: bool = false,
    /// Passed after `--`; reachable from OS.get_cmdline_user_args().
    user_args: []const []const u8 = &.{},
    /// Input actions to hold for a range of frames. When any are
    /// given the run goes through a generated SceneTree script that loads the
    /// scene and drives Input.action_press/release, so movement and buttons
    /// can be exercised without a hand-written test path.
    presses: []const Press = &.{},
    /// The main scene from project.godot, needed by the press script when
    /// `scene` is null. Resolved by the caller.
    main_scene: ?[]const u8 = null,
    /// Mouse clicks on a node, by viewport path, on a frame.
    clicks: []const Click = &.{},
    /// Real key presses held over a frame range: what a Button's shortcut
    /// and the input map's key bindings both see, which an action does not.
    keys: []const KeyPress = &.{},
    /// The cursor moved over a node, by viewport path, on a frame, with no
    /// click: the hover style, without the press a click brings.
    hovers: []const Click = &.{},
    /// Text typed into a LineEdit or TextEdit, by viewport path, on a frame.
    types: []const TypeText = &.{},
    /// Keyboard focus moved to a node, by viewport path, on a frame.
    focuses: []const Focus = &.{},
    /// Leave the synthetic cursor on the node after a click, so the frame
    /// shows its hover style. By default the cursor is moved off-screen after
    /// the release and the node draws normally again.
    keep_cursor: bool = false,
    /// Add a camera framing the scene, and a light if it has none, for a 3D
    /// scene with no Camera3D. Never written to the scene's file.
    auto_camera: bool = false,
    /// Also keep these frames (as Godot numbers them, from 0): frame 0 for a
    /// before-and-after pair, a mid-run number for a state such as a menu
    /// part-way open.
    frames_at: []const u32 = &.{},
    /// Lines of the log to return inline.
    log_lines: usize = 40,
    /// Values to read from the running tree, and to check when one carries
    /// an expectation.
    reads: []const Read = &.{},
};

/// One value read from the running tree, and what it is expected to be when
/// `op` is set. Asked for by a frame number, read at the end of that frame:
/// after its `_physics_process` and `_process`, which is what the frame's
/// picture shows.
pub const Read = struct {
    node_path: []const u8,
    /// A property, or a path into one (`position:x`). Empty reads the node
    /// itself: its class, its script and its children's names.
    property: []const u8 = "",
    /// Counted from 1, as a click's is; 0 is the run's last frame.
    frame: u32 = 0,
    /// `=`, `!=`, `<`, `<=`, `>` or `>=`; empty for a plain read.
    op: []const u8 = "",
    expected: []const u8 = "",
};

/// `/root/Main/Score:text`, `/root/Main/Player:position:x@30`, or a node
/// alone, `/root/Main/HUD@5`. The frame is the digits after the last `@`.
pub fn parseRead(text: []const u8) ?Read {
    var target = text;
    var frame: u32 = 0;
    if (std.mem.lastIndexOfScalar(u8, text, '@')) |at| {
        const digits = text[at + 1 ..];
        if (digits.len != 0 and at != 0) {
            if (std.fmt.parseInt(u32, digits, 10)) |n| {
                if (n == 0) return null;
                frame = n;
                target = text[0..at];
            } else |_| {}
        }
    }
    const colon = std.mem.indexOfScalar(u8, target, ':') orelse target.len;
    const node_path = target[0..colon];
    if (node_path.len == 0) return null;
    const property = if (colon == target.len) "" else target[colon + 1 ..];
    if (colon != target.len and property.len == 0) return null;
    return .{ .node_path = node_path, .property = property, .frame = frame };
}

/// `/root/Main/Score:text@29=Score: 1`, `/root/Main/Player:position:x>100`,
/// `/root/Main:target!=null`, `/root/Main/Enemies:get_child_count()=2`, and
/// for a node alone `/root/Legacy=absent` or `=present`. The operator is the first of `=`, `!=`, `<`,
/// `<=`, `>`, `>=` in the text, since a node path, a property and a frame
/// hold none of those characters; everything after it is the value.
pub fn parseExpect(text: []const u8) ?Read {
    const at = std.mem.indexOfAny(u8, text, "=!<>") orelse return null;
    var op: []const u8 = text[at .. at + 1];
    var rest = text[at + 1 ..];
    if (rest.len != 0 and rest[0] == '=') {
        op = if (text[at] == '=') "=" else text[at .. at + 2];
        rest = rest[1..];
    } else if (text[at] == '!') return null;
    var read = parseRead(text[0..at]) orelse return null;
    // A node alone can only be said to be there or not.
    if (read.property.len == 0 and !(std.mem.eql(u8, op, "=") and (std.mem.eql(u8, rest, "absent") or std.mem.eql(u8, rest, "present")))) return null;
    read.op = op;
    read.expected = rest;
    return read;
}

/// What the driver found for one `Read`, from its line in the log.
pub const ReadResult = struct {
    /// `ok`, `no_node`, `no_property`, `is_method` (a method named without
    /// `()`), `no_method`, `needs_arguments` (a method that cannot be called
    /// with none), `not_comparable` (a `<` or `>` on something that is not a
    /// number), or `not_reached` when the run ended before the frame.
    status: []const u8 = "not_reached",
    frame: u32 = 0,
    /// The value as Godot writes it: `"Score: 1"`, `Vector2(3, 4)`, a node's
    /// path for a node, `null`.
    value: []const u8 = "",
    type: []const u8 = "",
    /// For a node read on its own, and what a failed read stopped on.
    class: []const u8 = "",
    /// The property or method a read with a call in it stopped at.
    member: []const u8 = "",
    script: []const u8 = "",
    children: []const []const u8 = &.{},
    /// Whether an expectation held; false for anything but `ok`.
    pass: bool = false,
};

pub const Click = struct {
    node_path: []const u8,
    frame: u32,
};

/// `/root/Main/HUD/PauseButton@20`: left-click the centre of that node on
/// frame 20 (press) and release on the next.
pub fn parseClick(text: []const u8) ?Click {
    const at = std.mem.lastIndexOfScalar(u8, text, '@') orelse return null;
    if (at == 0) return null;
    const frame = std.fmt.parseInt(u32, text[at + 1 ..], 10) catch return null;
    if (frame == 0) return null;
    return .{ .node_path = text[0..at], .frame = frame };
}

pub const KeyPress = struct {
    /// Godot's `Key` code.
    keycode: i32,
    ctrl: bool = false,
    shift: bool = false,
    alt: bool = false,
    meta: bool = false,
    start: u32,
    end: u32,
};

/// `enter@20`, `ctrl+s@10`, `space@5..30`: a key with any modifiers, held
/// over a frame range. `keycodeFor` maps a key name to Godot's code; the
/// caller passes project_input's, so this stays free of the input tables.
pub fn parseKey(text: []const u8, keycodeFor: *const fn ([]const u8) ?i32) ?KeyPress {
    const at = std.mem.lastIndexOfScalar(u8, text, '@') orelse return null;
    const range = parseFrameRange(text[at + 1 ..]) orelse return null;
    var key: KeyPress = .{ .keycode = 0, .start = range.start, .end = range.end };
    var parts = std.mem.splitScalar(u8, text[0..at], '+');
    var name: ?[]const u8 = null;
    while (parts.next()) |part| {
        if (name) |previous| {
            // Everything before the last part is a modifier.
            if (std.ascii.eqlIgnoreCase(previous, "ctrl") or std.ascii.eqlIgnoreCase(previous, "control")) key.ctrl = true //
            else if (std.ascii.eqlIgnoreCase(previous, "shift")) key.shift = true //
            else if (std.ascii.eqlIgnoreCase(previous, "alt")) key.alt = true //
            else if (std.ascii.eqlIgnoreCase(previous, "meta") or std.ascii.eqlIgnoreCase(previous, "cmd")) key.meta = true //
            else return null;
        }
        name = part;
    }
    key.keycode = keycodeFor(name orelse return null) orelse return null;
    return key;
}

pub const TypeText = struct {
    node_path: []const u8,
    frame: u32,
    text: []const u8,
};

/// `/root/Main/%Email@10=someone@example.com`: focus that node on frame 10 and
/// type the text into it.
///
/// The frame is read from between the last `@` and the first `=`, so both an
/// address in the text and an `=` in a password survive.
pub fn parseTypeText(text: []const u8) ?TypeText {
    const equals = std.mem.indexOfScalar(u8, text, '=') orelse return null;
    const target = text[0..equals];
    const at = std.mem.lastIndexOfScalar(u8, target, '@') orelse return null;
    if (at == 0) return null;
    const frame = std.fmt.parseInt(u32, target[at + 1 ..], 10) catch return null;
    if (frame == 0) return null;
    return .{ .node_path = target[0..at], .frame = frame, .text = text[equals + 1 ..] };
}

pub const Focus = struct {
    node_path: []const u8,
    frame: u32,
};

/// `/root/Main/%Email@10`: give that node keyboard focus on frame 10.
pub fn parseFocus(text: []const u8) ?Focus {
    const click = parseClick(text) orelse return null;
    return .{ .node_path = click.node_path, .frame = click.frame };
}

pub const Press = struct {
    action: []const u8,
    /// First frame (1-based) the action is held on.
    start: u32,
    /// Last frame the action is held on, inclusive.
    end: u32,
};

/// `name@10..40` holds an action over a frame range; `name@10` presses it
/// on one frame.
pub fn parsePress(text: []const u8) ?Press {
    const at = std.mem.indexOfScalar(u8, text, '@') orelse return null;
    const action = text[0..at];
    if (action.len == 0) return null;
    const range = parseFrameRange(text[at + 1 ..]) orelse return null;
    return .{ .action = action, .start = range.start, .end = range.end };
}

const FrameRange = struct { start: u32, end: u32 };

/// `10..40` or `10`: frames counted from 1, the end inclusive.
fn parseFrameRange(range: []const u8) ?FrameRange {
    if (std.mem.indexOf(u8, range, "..")) |dots| {
        const start = std.fmt.parseInt(u32, range[0..dots], 10) catch return null;
        const end = std.fmt.parseInt(u32, range[dots + 2 ..], 10) catch return null;
        if (end < start or start == 0) return null;
        return .{ .start = start, .end = end };
    }
    const frame = std.fmt.parseInt(u32, range, 10) catch return null;
    if (frame == 0) return null;
    return .{ .start = frame, .end = frame };
}

pub const Result = struct {
    godot: []const u8,
    import_exit: ?u8 = null,
    exit: ?u8 = null,
    signal: ?[]const u8 = null,
    frame: ?[]const u8 = null,
    frames_written: usize = 0,
    log_path: []const u8,
    /// The last lines of the log, so a client need not read the file.
    log_tail: []const u8 = "",
    errors: []const []const u8,
    /// The log's warning lines, each with the indented lines under it. A
    /// warning does not fail a run.
    warnings: []const []const u8 = &.{},
    stderr_tail: []const u8,
    duration_ms: i64,
    /// Path of the generated press script, when one was used.
    driver_script: ?[]const u8 = null,
    /// Paths of the frames kept for `frames_at`, in the order asked for.
    frame_at_paths: []const []const u8 = &.{},
    /// The driver's lines about keys that came from the desktop rather than
    /// the run (at most five, as it prints them).
    stray_keys: []const []const u8 = &.{},
    /// One per `Options.reads`, in the same order.
    reads: []const ReadResult = &.{},
};

pub const Error = error{
    GodotNotFound,
    OutOfMemory,
    Io,
    SpawnFailed,
};

const macos_default = "/Applications/Godot.app/Contents/MacOS/Godot";
pub const default_capture_dir = ".godot/godot-cli";

/// The binary: an explicit path, then `$GODOT`, then `godot` on `$PATH`,
/// then the macOS app bundle.
pub fn locateGodot(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, explicit: ?[]const u8) Error![]const u8 {
    if (explicit) |path| return allocator.dupe(u8, path) catch return error.OutOfMemory;
    if (environ.getAlloc(allocator, "GODOT")) |value| {
        if (value.len != 0) return value;
    } else |_| {}
    if (environ.getAlloc(allocator, "PATH")) |path_list| {
        var it = std.mem.splitScalar(u8, path_list, std.fs.path.delimiter);
        while (it.next()) |dir| {
            if (dir.len == 0) continue;
            const candidate = std.fs.path.join(allocator, &.{ dir, "godot" }) catch return error.OutOfMemory;
            if (std.Io.Dir.cwd().access(io, candidate, .{})) |_| return candidate else |_| {}
        }
    } else |_| {}
    if (std.Io.Dir.cwd().access(io, macos_default, .{})) |_| {
        return allocator.dupe(u8, macos_default) catch return error.OutOfMemory;
    } else |_| {}
    return error.GodotNotFound;
}

fn ensureCaptureDir(allocator: std.mem.Allocator, io: std.Io, root: []const u8, capture_dir: []const u8) Error!void {
    const dir_path = std.fs.path.join(allocator, &.{ root, capture_dir }) catch return error.OutOfMemory;
    std.Io.Dir.cwd().createDirPath(io, dir_path) catch return error.Io;
    const ignore_path = std.fs.path.join(allocator, &.{ dir_path, ".gdignore" }) catch return error.OutOfMemory;
    if (std.Io.Dir.cwd().access(io, ignore_path, .{})) |_| {} else |_| {
        const file = std.Io.Dir.cwd().createFile(io, ignore_path, .{}) catch return error.Io;
        file.close(io);
    }
}

/// Spawn a child and collect its output. The CLI's Io is the single-threaded
/// global, whose allocator is `.failing`, so spawning through it fails with
/// OutOfMemory; a threaded Io with a real allocator is made for the call.
pub fn runProcess(allocator: std.mem.Allocator, environ: std.process.Environ, root: []const u8, argv: []const []const u8) Error!std.process.RunResult {
    var threaded = std.Io.Threaded.init(std.heap.page_allocator, .{ .environ = environ });
    defer threaded.deinit();
    const spawn_io = threaded.io();
    return std.process.run(allocator, spawn_io, .{
        .argv = argv,
        .cwd = .{ .path = root },
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.SpawnFailed,
    };
}

fn runGodot(allocator: std.mem.Allocator, environ: std.process.Environ, root: []const u8, argv: []const []const u8) Error!std.process.RunResult {
    return runProcess(allocator, environ, root, argv);
}

fn exitCode(term: std.process.Child.Term) ?u8 {
    return switch (term) {
        .exited => |code| code,
        else => null,
    };
}

pub fn run(allocator: std.mem.Allocator, io: std.Io, environ: std.process.Environ, options: Options) Error!Result {
    const started = std.Io.Clock.Timestamp.now(io, .real);
    const godot = try locateGodot(allocator, io, environ, options.godot);
    try ensureCaptureDir(allocator, io, options.project_root, options.capture_dir);

    var result = Result{
        .godot = godot,
        .log_path = std.fs.path.join(allocator, &.{ options.project_root, options.capture_dir, "godot.log" }) catch return error.OutOfMemory,
        .errors = &.{},
        .stderr_tail = "",
        .duration_ms = 0,
    };

    // Frames from an earlier run would otherwise be counted and could be
    // picked as the "last" frame when this run writes fewer.
    if (!options.headless) try clearCapture(allocator, io, options);

    if (options.import) {
        const import_run = try runGodot(allocator, environ, options.project_root, &.{ godot, "--headless", "--path", ".", "--import", "--quit" });
        result.import_exit = exitCode(import_run.term);
    }

    // Frame and log paths are relative to the project, and Godot runs with the
    // project as its working directory, so both forms resolve the same way.
    const shot_pattern = allocator.print("{s}/shot.png", .{options.capture_dir}) catch return error.OutOfMemory;
    const log_relative = allocator.print("{s}/godot.log", .{options.capture_dir}) catch return error.OutOfMemory;
    const frames_text = allocator.print("{d}", .{options.frames}) catch return error.OutOfMemory;

    var script_relative: ?[]const u8 = null;
    if (options.presses.len != 0 or options.clicks.len != 0 or options.keys.len != 0 or options.hovers.len != 0 or options.types.len != 0 or options.focuses.len != 0 or options.reads.len != 0 or options.auto_camera) {
        script_relative = try writeDriverScript(allocator, io, options);
        result.driver_script = std.fs.path.join(allocator, &.{ options.project_root, script_relative.? }) catch return error.OutOfMemory;
    }
    const argv = try buildArgv(allocator, options, godot, script_relative, shot_pattern, log_relative, frames_text);

    const game_run = try runGodot(allocator, environ, options.project_root, argv);
    result.exit = exitCode(game_run.term);
    result.signal = switch (game_run.term) {
        .signal => |sig| allocator.print("{d}", .{@backingInt(sig)}) catch return error.OutOfMemory,
        else => null,
    };
    result.stderr_tail = try tail(allocator, game_run.stderr, 20);

    // Frames: keep the highest-numbered one, drop the rest and the .wav
    // Godot writes beside them, so a sixty-frame run leaves one file.
    if (!options.headless) {
        try collectFrames(allocator, io, options, &result);
    }

    result.errors = try errorLines(allocator, io, result.log_path);
    result.warnings = try warningLines(allocator, io, result.log_path);
    const log_text = std.Io.Dir.cwd().readFileAlloc(io, result.log_path, allocator, .unlimited) catch "";
    result.reads = try readResults(allocator, log_text, options.reads.len);
    result.log_tail = try tail(allocator, try withoutReadLines(allocator, log_text), options.log_lines);
    result.stray_keys = try strayKeyLines(allocator, log_text);
    result.duration_ms = started.durationTo(.now(io, .real)).raw.toMilliseconds();
    return result;
}

const stray_key_prefix = "godot-cli: stray key: ";
const read_prefix = "godot-cli: read: ";

/// The driver prints one JSON line per read; `i` is the read's place in
/// `Options.reads`. A read with no line was never reached.
fn readResults(allocator: std.mem.Allocator, log_text: []const u8, count: usize) Error![]const ReadResult {
    const results = allocator.alloc(ReadResult, count) catch return error.OutOfMemory;
    for (results) |*entry| entry.* = .{};
    var it = std.mem.splitScalar(u8, log_text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (!std.mem.startsWith(u8, line, read_prefix)) continue;
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, allocator, line[read_prefix.len..], .{}) catch continue;
        if (parsed != .object) continue;
        const object = parsed.object;
        const index_value = object.get("i") orelse continue;
        const index: usize = switch (index_value) {
            .integer => |n| if (n < 0) continue else @intCast(n),
            .float => |f| if (f < 0) continue else @intFromFloat(f),
            else => continue,
        };
        if (index >= count) continue;
        var entry: ReadResult = .{};
        entry.status = jsonText(object, "status") orelse "ok";
        entry.value = jsonText(object, "value") orelse "";
        entry.type = jsonText(object, "type") orelse "";
        entry.class = jsonText(object, "class") orelse "";
        entry.script = jsonText(object, "script") orelse "";
        entry.member = jsonText(object, "member") orelse "";
        if (object.get("frame")) |frame| entry.frame = switch (frame) {
            .integer => |n| @intCast(@max(n, 0)),
            .float => |f| @intFromFloat(@max(f, 0)),
            else => 0,
        };
        if (object.get("pass")) |pass| entry.pass = pass == .bool and pass.bool;
        if (object.get("children")) |children| if (children == .array) {
            var names: std.ArrayList([]const u8) = .empty;
            for (children.array.items) |child| if (child == .string) {
                names.append(allocator, child.string) catch return error.OutOfMemory;
            };
            entry.children = names.items;
        };
        results[index] = entry;
    }
    return results;
}

fn jsonText(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = object.get(key) orelse return null;
    return if (value == .string) value.string else null;
}

/// The log without the driver's read lines, which the result carries as
/// data and which would otherwise crowd the game's own lines out of the tail.
fn withoutReadLines(allocator: std.mem.Allocator, log_text: []const u8) Error![]const u8 {
    if (std.mem.indexOf(u8, log_text, read_prefix) == null) return log_text;
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, log_text, '\n');
    var first = true;
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, read_prefix)) continue;
        if (!first) out.append(allocator, '\n') catch return error.OutOfMemory;
        first = false;
        out.appendSlice(allocator, line) catch return error.OutOfMemory;
    }
    return out.items;
}

test "read syntax" {
    const plain = parseRead("/root/Main/Score:text").?;
    try std.testing.expectEqualStrings("/root/Main/Score", plain.node_path);
    try std.testing.expectEqualStrings("text", plain.property);
    try std.testing.expectEqual(@as(u32, 0), plain.frame);
    const nested = parseRead("/root/Main/Player:position:x@30").?;
    try std.testing.expectEqualStrings("position:x", nested.property);
    try std.testing.expectEqual(@as(u32, 30), nested.frame);
    const node = parseRead("/root/Main/HUD@5").?;
    try std.testing.expectEqualStrings("", node.property);
    try std.testing.expectEqual(@as(u32, 5), node.frame);
    try std.testing.expect(parseRead(":text") == null);
    try std.testing.expect(parseRead("/root/Main:") == null);
    try std.testing.expect(parseRead("/root/Main:text@0") == null);
}

test "expect syntax keeps everything after the operator, an = in the value included" {
    const equal = parseExpect("/root/Main/Score:text@29=Score: 1").?;
    try std.testing.expectEqualStrings("=", equal.op);
    try std.testing.expectEqualStrings("Score: 1", equal.expected);
    try std.testing.expectEqual(@as(u32, 29), equal.frame);
    try std.testing.expectEqualStrings("=", parseExpect("/root/A:b==1").?.op);
    const more = parseExpect("/root/Main/Player:position:x>100").?;
    try std.testing.expectEqualStrings(">", more.op);
    try std.testing.expectEqualStrings("100", more.expected);
    try std.testing.expectEqualStrings(">=", parseExpect("/root/A:b>=1").?.op);
    const not_null = parseExpect("/root/Main:target!=null").?;
    try std.testing.expectEqualStrings("!=", not_null.op);
    try std.testing.expectEqualStrings("null", not_null.expected);
    try std.testing.expectEqualStrings("a=b", parseExpect("/root/A:text=a=b").?.expected);
    try std.testing.expect(parseExpect("/root/A=1") == null);
    try std.testing.expect(parseExpect("/root/A!=absent") == null);
    const gone = parseExpect("/root/Legacy@5=absent").?;
    try std.testing.expectEqualStrings("/root/Legacy", gone.node_path);
    try std.testing.expectEqualStrings("", gone.property);
    try std.testing.expectEqualStrings("absent", gone.expected);
    try std.testing.expectEqual(@as(u32, 5), gone.frame);
    try std.testing.expectEqualStrings("present", parseExpect("/root/Main=present").?.expected);
    const call = parseExpect("/root/Main/Enemies:get_child_count()>=2").?;
    try std.testing.expectEqualStrings("get_child_count()", call.property);
    try std.testing.expectEqualStrings(">=", call.op);
    try std.testing.expect(parseExpect("/root/A:b!1") == null);
    try std.testing.expect(parseExpect("/root/A:b") == null);
}

test "read lines come out of the log in the order asked for, and out of the tail" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const log =
        \\started
        \\godot-cli: read: {"i":1,"frame":30,"status":"ok","value":"\"Score: 1\"","type":"String","pass":false}
        \\godot-cli: read: {"i":0,"frame":5,"status":"ok","class":"Control","children":["Bar","Icon"]}
        \\done
    ;
    const results = try readResults(arena, log, 3);
    try std.testing.expectEqualStrings("Control", results[0].class);
    try std.testing.expectEqual(@as(usize, 2), results[0].children.len);
    try std.testing.expectEqualStrings("\"Score: 1\"", results[1].value);
    try std.testing.expectEqual(@as(u32, 30), results[1].frame);
    try std.testing.expectEqualStrings("not_reached", results[2].status);
    try std.testing.expectEqualStrings("started\ndone", try withoutReadLines(arena, log));
}

fn strayKeyLines(allocator: std.mem.Allocator, log_text: []const u8) Error![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, log_text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, line, stray_key_prefix)) {
            lines.append(allocator, line["godot-cli: ".len..]) catch return error.OutOfMemory;
        }
    }
    return lines.toOwnedSlice(allocator) catch error.OutOfMemory;
}

test "stray key lines are read from the log" {
    const log =
        \\Movie Maker mode enabled
        \\godot-cli: stray key: P at frame 57 was not sent by this run
        \\Game paused
        \\
    ;
    const lines = try strayKeyLines(std.testing.allocator, log);
    defer std.testing.allocator.free(lines);
    try std.testing.expectEqual(@as(usize, 1), lines.len);
    try std.testing.expect(std.mem.startsWith(u8, lines[0], "stray key: P at frame 57"));
}

/// The Godot command line for the run itself, kept apart from running it so
/// the flags can be asserted without a Godot install.
fn buildArgv(
    allocator: std.mem.Allocator,
    options: Options,
    godot: []const u8,
    script_relative: ?[]const u8,
    shot_pattern: []const u8,
    log_relative: []const u8,
    frames_text: []const u8,
) Error![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(allocator, &.{ godot, "--path", "." }) catch return error.OutOfMemory;
    if (options.headless) argv.append(allocator, "--headless") catch return error.OutOfMemory;
    if (script_relative) |relative| {
        argv.appendSlice(allocator, &.{ "--script", relative }) catch return error.OutOfMemory;
    } else if (options.scene) |scene| argv.append(allocator, scene) catch return error.OutOfMemory;
    if (!options.headless) {
        argv.appendSlice(allocator, &.{ "--resolution", options.resolution, "--write-movie", shot_pattern }) catch return error.OutOfMemory;
    }
    // Godot advances physics off the wall clock, while --quit-after counts
    // main-loop iterations. Left alone, a 40-frame headless run reaches
    // physics frame 18 on this machine and fewer on a busier one, so a click
    // scheduled at 20 never happens and the run still exits 0. --write-movie
    // forces this same flag (main.cpp), which is why a windowed run was
    // already steady; passing the project's physics rate makes one iteration
    // one physics step, and one frame mean the same thing in both.
    const fixed_fps_text = allocator.print("{d}", .{options.physics_fps}) catch return error.OutOfMemory;
    argv.appendSlice(allocator, &.{ "--fixed-fps", fixed_fps_text }) catch return error.OutOfMemory;
    argv.appendSlice(allocator, &.{ "--quit-after", frames_text, "--log-file", log_relative, "--no-header" }) catch return error.OutOfMemory;
    if (options.user_args.len != 0) {
        argv.append(allocator, "--") catch return error.OutOfMemory;
        argv.appendSlice(allocator, options.user_args) catch return error.OutOfMemory;
    }
    return argv.items;
}

/// A SceneTree script that loads the scene and holds the requested actions
/// over their frame ranges. Godot has no flag for injecting input, and this
/// is what the trial agents wrote by hand each time.
fn writeDriverScript(allocator: std.mem.Allocator, io: std.Io, options: Options) Error![]const u8 {
    const scene_arg = options.scene orelse options.main_scene orelse return error.Io;
    const scene_res = if (std.mem.startsWith(u8, scene_arg, "res://")) scene_arg else allocator.print("res://{s}", .{std.mem.trimStart(u8, scene_arg, "./")}) catch return error.OutOfMemory;

    var out: std.Io.Writer.Allocating = .init(allocator);
    const w = &out.writer;
    w.writeAll("# Written by godot-cli project run; safe to delete.\nextends SceneTree\n\n") catch return error.OutOfMemory;
    w.print("const SCENE := \"{s}\"\nconst PRESSES := [", .{scene_res}) catch return error.OutOfMemory;
    for (options.presses, 0..) |press, i| {
        w.print("{s}[\"{s}\", {d}, {d}]", .{ if (i == 0) "" else ", ", press.action, press.start, press.end }) catch return error.OutOfMemory;
    }
    w.writeAll("]\nconst CLICKS := [") catch return error.OutOfMemory;
    for (options.clicks, 0..) |click, i| {
        w.print("{s}[\"{s}\", {d}]", .{ if (i == 0) "" else ", ", click.node_path, click.frame }) catch return error.OutOfMemory;
    }
    w.writeAll("]\nconst KEYS := [") catch return error.OutOfMemory;
    for (options.keys, 0..) |key, i| {
        w.print("{s}[{d}, {s}, {s}, {s}, {s}, {d}, {d}]", .{ if (i == 0) "" else ", ", key.keycode, if (key.ctrl) "true" else "false", if (key.shift) "true" else "false", if (key.alt) "true" else "false", if (key.meta) "true" else "false", key.start, key.end }) catch return error.OutOfMemory;
    }
    w.writeAll("]\nconst HOVERS := [") catch return error.OutOfMemory;
    for (options.hovers, 0..) |hover, i| {
        w.print("{s}[\"{s}\", {d}]", .{ if (i == 0) "" else ", ", hover.node_path, hover.frame }) catch return error.OutOfMemory;
    }
    w.writeAll("]\nconst TYPES := [") catch return error.OutOfMemory;
    for (options.types, 0..) |entry, i| {
        w.print("{s}[\"{s}\", {d}, ", .{ if (i == 0) "" else ", ", entry.node_path, entry.frame }) catch return error.OutOfMemory;
        writeGdStringLiteral(w, entry.text) catch return error.OutOfMemory;
        w.writeAll("]") catch return error.OutOfMemory;
    }
    w.writeAll("]\nconst FOCUSES := [") catch return error.OutOfMemory;
    for (options.focuses, 0..) |entry, i| {
        w.print("{s}[\"{s}\", {d}]", .{ if (i == 0) "" else ", ", entry.node_path, entry.frame }) catch return error.OutOfMemory;
    }
    w.writeAll("]\nconst READS := [") catch return error.OutOfMemory;
    for (options.reads, 0..) |read, i| {
        w.print("{s}[{d}, ", .{ if (i == 0) "" else ", ", i }) catch return error.OutOfMemory;
        writeGdStringLiteral(w, read.node_path) catch return error.OutOfMemory;
        w.writeAll(", ") catch return error.OutOfMemory;
        writeGdStringLiteral(w, read.property) catch return error.OutOfMemory;
        w.print(", {d}, \"{s}\", ", .{ if (read.frame == 0) options.frames else read.frame, read.op }) catch return error.OutOfMemory;
        writeGdStringLiteral(w, read.expected) catch return error.OutOfMemory;
        w.writeAll("]") catch return error.OutOfMemory;
    }
    w.print("]\nconst KEEP_CURSOR := {s}\n", .{if (options.keep_cursor) "true" else "false"}) catch return error.OutOfMemory;
    w.print("const AUTO_CAMERA := {s}\n", .{if (options.auto_camera) "true" else "false"}) catch return error.OutOfMemory;
    // The headless display server reports no window size, which leaves the
    // root viewport at 64x64 and every Control laid out inside that corner.
    // The driver puts the project's own size back, so a headless run lays out
    // and picks input the way a windowed one does.
    const cross = std.mem.indexOfScalar(u8, options.resolution, 'x') orelse options.resolution.len;
    const width = std.fmt.parseInt(u32, options.resolution[0..cross], 10) catch 640;
    const height = if (cross == options.resolution.len) 360 else std.fmt.parseInt(u32, options.resolution[cross + 1 ..], 10) catch 360;
    w.print("const VIEWPORT := Vector2i({d}, {d})\n", .{ width, height }) catch return error.OutOfMemory;
    // Presses go through parse_input_event as well as the polled action
    // state, so Controls (a focused Button on ui_accept) and scripts polling
    // Input.get_vector both see them. Clicks are a mouse press at the node's
    // centre, released on the next frame, which is what a Button needs.
    //
    // After the release the viewport's cursor is moved off-screen, so the
    // clicked Control gets NOTIFICATION_MOUSE_EXIT and the last frame shows
    // its normal style instead of its hover style. This is a synthetic event
    // through Input.parse_input_event: nothing warps the real pointer.
    w.writeAll(
        \\const AWAY := Vector2(-10000, -10000)
        \\var _frame := 0
        \\var _hovering := ""
        \\# Keys this run sent and the game has not yet seen, as
        \\# [keycode, pressed, unicode], so a key that arrives without being on
        \\# the list came from the desktop and can be named in the log.
        \\var _sent_keys := []
        \\var _stray_keys := 0
        \\
        \\func _initialize() -> void:
        \\    # Not _init(): that runs while the custom main loop is being
        \\    # instantiated, which Godot does before it registers autoload
        \\    # names as script globals (main.cpp sets the main loop, then
        \\    # loads autoloads, then calls initialize). Loading the scene
        \\    # from _init() makes any script naming an autoload fail to
        \\    # compile, so nothing runs at all.
        \\    var packed: PackedScene = load(SCENE)
        \\    if packed == null:
        \\        push_error("godot-cli: cannot load " + SCENE)
        \\        quit(1)
        \\        return
        \\    var instance := packed.instantiate()
        \\    root.add_child(instance)
        \\    # change_scene_to_file removes `current_scene` and nothing else
        \\    # (scene_tree.cpp), so leaving it null means a transition adds the
        \\    # new screen and keeps the old one: both draw at once, and a
        \\    # sign-in that lands on the next screen looks broken.
        \\    current_scene = instance
        \\    # Counting frames from here keeps click and press frames
        \\    # relative to the scene being in the tree.
        \\    physics_frame.connect(_tick)
        \\    root.window_input.connect(_on_window_input)
        \\    if not READS.is_empty():
        \\        var probe := Probe.new()
        \\        probe.name = "GodotCliProbe"
        \\        probe.after_frame = _read_due
        \\        probe.process_priority = 2147483647
        \\        probe.process_mode = Node.PROCESS_MODE_ALWAYS
        \\        root.add_child(probe)
        \\
        \\# A value is read at the end of its frame: after every node's
        \\# _physics_process and _process, and after the calls those deferred,
        \\# which is the state the frame's picture is drawn from. Nothing but a
        \\# node processing last can be called there, so the run adds one to
        \\# the root, outside the scene.
        \\class Probe extends Node:
        \\    var after_frame: Callable
        \\    func _process(_delta: float) -> void:
        \\        after_frame.call_deferred()
        \\
        \\# Godot's own text for a value, except that an object is named and
        \\# not written out in full: a node by its path, a saved resource by
        \\# its file, anything else by its class.
        \\func _value_text(value, depth := 0) -> String:
        \\    if typeof(value) == TYPE_OBJECT:
        \\        if value == null or not is_instance_valid(value):
        \\            return "null"
        \\        if value is Node:
        \\            return str(value.get_path()) if value.is_inside_tree() else "<" + value.get_class() + " outside the tree>"
        \\        if value is Resource and value.resource_path != "":
        \\            return value.resource_path
        \\        return "<" + value.get_class() + ">"
        \\    var text := ""
        \\    if typeof(value) == TYPE_ARRAY and depth < 4:
        \\        var parts := PackedStringArray()
        \\        for item in value:
        \\            parts.append(_value_text(item, depth + 1))
        \\        text = "[" + ", ".join(parts) + "]"
        \\    elif typeof(value) == TYPE_DICTIONARY and depth < 4:
        \\        var parts := PackedStringArray()
        \\        for key in value:
        \\            parts.append(_value_text(key, depth + 1) + ": " + _value_text(value[key], depth + 1))
        \\        text = "{" + ", ".join(parts) + "}"
        \\    else:
        \\        text = var_to_str(value)
        \\    return text if text.length() <= 2000 else text.left(2000) + "..."
        \\
        \\func _value_type(value) -> String:
        \\    if typeof(value) == TYPE_OBJECT:
        \\        return value.get_class() if value != null and is_instance_valid(value) else "Nil"
        \\    return type_string(typeof(value))
        \\
        \\func _is_number(value) -> bool:
        \\    return typeof(value) == TYPE_INT or typeof(value) == TYPE_FLOAT
        \\
        \\# The expected text is tried three ways: as the value's own text
        \\# (Vector2(3, 4), a node's path, null), as what print() shows (so a
        \\# String needs no quotes), and parsed as a value, where numbers and
        \\# the float types are compared approximately.
        \\func _equal(actual, expected: String) -> bool:
        \\    if _value_text(actual) == expected:
        \\        return true
        \\    if typeof(actual) == TYPE_OBJECT:
        \\        return actual is Node and is_instance_valid(actual) and String(actual.name) == expected
        \\    if str(actual) == expected:
        \\        return true
        \\    var want = str_to_var(expected)
        \\    if _is_number(actual) and _is_number(want):
        \\        return is_equal_approx(float(actual), float(want))
        \\    if typeof(want) != typeof(actual):
        \\        return false
        \\    match typeof(actual):
        \\        TYPE_VECTOR2, TYPE_VECTOR3, TYPE_VECTOR4, TYPE_COLOR, TYPE_RECT2, TYPE_QUATERNION, TYPE_TRANSFORM2D, TYPE_TRANSFORM3D, TYPE_BASIS, TYPE_PLANE, TYPE_AABB:
        \\            return actual.is_equal_approx(want)
        \\    return actual == want
        \\
        \\# null when the two cannot be ordered, which fails the expectation
        \\# with the reason in the result.
        \\func _holds(actual, op: String, expected: String):
        \\    if op == "=":
        \\        return _equal(actual, expected)
        \\    if op == "!=":
        \\        return not _equal(actual, expected)
        \\    var want = str_to_var(expected)
        \\    if not (_is_number(actual) and _is_number(want)):
        \\        return null
        \\    var a := float(actual)
        \\    var b := float(want)
        \\    match op:
        \\        "<": return a < b
        \\        "<=": return a <= b or is_equal_approx(a, b)
        \\        ">": return a > b
        \\        ">=": return a >= b or is_equal_approx(a, b)
        \\    return null
        \\
        \\var _read_frame := 0
        \\
        \\func _read_due() -> void:
        \\    if _read_frame == _frame:
        \\        return
        \\    _read_frame = _frame
        \\    for read in READS:
        \\        if read[3] != _frame:
        \\            continue
        \\        var out := {"i": read[0], "frame": _frame, "status": "ok"}
        \\        var node := root.get_node_or_null(NodePath(read[1]))
        \\        var first: String = read[2].get_slice(":", 0)
        \\        if read[2] == "" and read[4] != "":
        \\            out["value"] = "absent" if node == null else "present"
        \\            out["type"] = "Nil" if node == null else node.get_class()
        \\            out["pass"] = out["value"] == read[5]
        \\        elif node == null:
        \\            out["status"] = "no_node"
        \\        elif "(" in read[2]:
        \\            # A method call somewhere in the path: walked a part at a
        \\            # time, since get_indexed reads properties only.
        \\            var walked := _walk(node, read[2])
        \\            if walked["status"] == "ok":
        \\                _report_value(out, walked["value"], read)
        \\            else:
        \\                out["status"] = walked["status"]
        \\                out["class"] = walked["class"]
        \\                out["member"] = walked["member"]
        \\        elif read[2] == "":
        \\            out["class"] = node.get_class()
        \\            var script = node.get_script()
        \\            if script != null:
        \\                out["script"] = script.resource_path
        \\            var names := []
        \\            for child in node.get_children():
        \\                names.append(String(child.name))
        \\            out["children"] = names
        \\        elif not (first in node):
        \\            out["status"] = "no_property"
        \\            out["class"] = node.get_class()
        \\        elif node.has_method(first) and typeof(node.get(first)) == TYPE_CALLABLE:
        \\            # A method's name reads as a Callable, which is never what
        \\            # was meant.
        \\            out["status"] = "is_method"
        \\            out["class"] = node.get_class()
        \\        else:
        \\            _report_value(out, node.get_indexed(NodePath(read[2])), read)
        \\        print("godot-cli: read: ", JSON.stringify(out))
        \\
        \\func _report_value(out: Dictionary, value, read: Array) -> void:
        \\    out["value"] = _value_text(value)
        \\    out["type"] = _value_type(value)
        \\    if read[4] != "":
        \\        var holds = _holds(value, read[4], read[5])
        \\        if holds == null:
        \\            out["status"] = "not_comparable"
        \\        else:
        \\            out["pass"] = holds
        \\
        \\# How many arguments a call must give: 0 when the method can be
        \\# called bare, -1 when the object has no such method.
        \\func _required_arguments(object: Object, method: String) -> int:
        \\    if not object.has_method(method):
        \\        return -1
        \\    for info in object.get_method_list():
        \\        if info["name"] == method:
        \\            return max(0, info["args"].size() - info["default_args"].size())
        \\    return 0
        \\
        \\func _type_name(value) -> String:
        \\    if typeof(value) == TYPE_OBJECT and value != null and is_instance_valid(value):
        \\        return value.get_class()
        \\    return type_string(typeof(value))
        \\
        \\# A read with a call in it, one part at a time: a part ending in ()
        \\# calls a method with no arguments, any other is a property, on an
        \\# object or on a value such as a Vector3 or a Basis.
        \\func _walk(node: Node, path: String) -> Dictionary:
        \\    var value = node
        \\    for part in path.split(":"):
        \\        var calls: bool = part.ends_with("()")
        \\        var member: String = part.trim_suffix("()")
        \\        var failed := {"status": "no_method" if calls else "no_property", "class": _type_name(value), "member": member}
        \\        if not member.is_valid_identifier():
        \\            return failed
        \\        if typeof(value) == TYPE_OBJECT:
        \\            if value == null or not is_instance_valid(value):
        \\                return failed
        \\            if calls:
        \\                var required := _required_arguments(value, member)
        \\                if required < 0:
        \\                    return failed
        \\                if required > 0:
        \\                    failed["status"] = "needs_arguments"
        \\                    return failed
        \\                value = value.call(member)
        \\            elif not (member in value):
        \\                return failed
        \\            elif value.has_method(member) and typeof(value.get(member)) == TYPE_CALLABLE:
        \\                failed["status"] = "is_method"
        \\                return failed
        \\            else:
        \\                value = value.get(member)
        \\        elif typeof(value) == TYPE_DICTIONARY and not calls:
        \\            if not value.has(member):
        \\                return failed
        \\            value = value[member]
        \\        elif typeof(value) == TYPE_NIL:
        \\            return failed
        \\        else:
        \\            var expression := Expression.new()
        \\            if expression.parse("v." + member + ("()" if calls else ""), ["v"]) != OK:
        \\                return failed
        \\            var got = expression.execute([value], null, false)
        \\            if expression.has_execute_failed():
        \\                return failed
        \\            value = got
        \\    return {"status": "ok", "value": value}
        \\
        \\# macOS gives a new window keyboard focus before any script runs, and
        \\# no setting changed at run time takes it back, so a key typed into
        \\# another app then lands in the game. Real and synthetic keys carry the
        \\# same device id, so the run cannot drop them; it says so instead.
        \\func _on_window_input(event: InputEvent) -> void:
        \\    if not (event is InputEventKey) or event.is_echo():
        \\        return
        \\    var key := event as InputEventKey
        \\    var index := _sent_keys.find([int(key.keycode), key.pressed, key.unicode])
        \\    if index >= 0:
        \\        _sent_keys.remove_at(index)
        \\        return
        \\    if not key.pressed:
        \\        return
        \\    _stray_keys += 1
        \\    if _stray_keys <= 5:
        \\        print("godot-cli: stray key: ", key.as_text(), " at frame ", _frame, " was not sent by this run, so most likely typed on the desktop while the run's window had keyboard focus; whatever it did is in this run's log and frames")
        \\
        \\func _action(name: String, pressed: bool) -> void:
        \\    if not InputMap.has_action(name):
        \\        push_error("godot-cli: no input action named " + name)
        \\        return
        \\    var event := InputEventAction.new()
        \\    event.action = name
        \\    event.pressed = pressed
        \\    event.strength = 1.0 if pressed else 0.0
        \\    Input.parse_input_event(event)
        \\    if pressed:
        \\        Input.action_press(name)
        \\    else:
        \\        Input.action_release(name)
        \\
        \\# A real key event, not an action: a Button's shortcut only sees key,
        \\# joypad-button and shortcut events (Viewport::_push_shortcut_input_internal),
        \\# and the input map turns the key into whatever actions bind it.
        \\func _key(spec: Array, pressed: bool) -> void:
        \\    var event := InputEventKey.new()
        \\    event.keycode = spec[0]
        \\    event.physical_keycode = spec[0]
        \\    event.ctrl_pressed = spec[1]
        \\    event.shift_pressed = spec[2]
        \\    event.alt_pressed = spec[3]
        \\    event.meta_pressed = spec[4]
        \\    event.pressed = pressed
        \\    _sent_keys.append([int(event.keycode), pressed, 0])
        \\    Input.parse_input_event(event)
        \\
        \\# The centre of a Control or the origin of a Node2D, on screen; null,
        \\# with an error in the log, when there is no such node or it lies
        \\# outside the viewport, where input cannot reach it.
        \\func _point(path: String, verb: String, check_viewport: bool):
        \\    var node := root.get_node_or_null(NodePath(path))
        \\    if node == null:
        \\        push_error("godot-cli: no node at " + path + " to " + verb)
        \\        return null
        \\    var at := Vector2.ZERO
        \\    if node is Control:
        \\        at = (node as Control).get_global_rect().get_center()
        \\    elif node is Node2D:
        \\        at = (node as Node2D).get_global_transform_with_canvas().origin
        \\    else:
        \\        push_error("godot-cli: " + path + " is not a Control or Node2D")
        \\        return null
        \\    # Outside the viewport reaches nothing, and used to do so in
        \\    # silence: the run passed while the button was never pressed.
        \\    if check_viewport and not Rect2(Vector2.ZERO, Vector2(root.size)).has_point(at):
        \\        push_error("godot-cli: " + path + " is at " + str(at) + ", outside the " + str(root.size) + " viewport, so the " + verb + " cannot reach it; the node is laid out beyond the window, or an ancestor has moved it off-screen")
        \\        return null
        \\    return at
        \\
        \\# Sent again every frame until a click, so a real pointer event
        \\# reaching the window (the desktop mouse crossing it) cannot clear
        \\# the hover before the frame is taken; one run lost it that way.
        \\func _hover(path: String) -> void:
        \\    var at = _point(path, "hover", true)
        \\    if at == null:
        \\        _hovering = ""
        \\        return
        \\    _hovering = path
        \\    var motion := InputEventMouseMotion.new()
        \\    motion.position = at
        \\    motion.global_position = at
        \\    Input.parse_input_event(motion)
        \\
        \\func _click(path: String, pressed: bool) -> void:
        \\    var at = _point(path, "click", pressed)
        \\    if at == null:
        \\        return
        \\    var event := InputEventMouseButton.new()
        \\    event.button_index = MOUSE_BUTTON_LEFT
        \\    event.pressed = pressed
        \\    event.position = at
        \\    event.global_position = at
        \\    # The release gets a motion to the same point too: a pointer event
        \\    # in between, where passthrough does not hold, leaves the press
        \\    # outside the button and the release then presses nothing.
        \\    var motion := InputEventMouseMotion.new()
        \\    motion.position = at
        \\    motion.global_position = at
        \\    Input.parse_input_event(motion)
        \\    Input.parse_input_event(event)
        \\
        \\func _focus(path: String) -> Control:
        \\    var node := root.get_node_or_null(NodePath(path))
        \\    if node == null:
        \\        push_error("godot-cli: no node at " + path)
        \\        return null
        \\    if not (node is Control):
        \\        push_error("godot-cli: " + path + " is not a Control, so it cannot take keyboard focus")
        \\        return null
        \\    var control := node as Control
        \\    control.grab_focus()
        \\    if not control.has_focus():
        \\        push_error("godot-cli: " + path + " did not take focus; its focus_mode may be None")
        \\        return null
        \\    return control
        \\
        \\func _type(path: String, text: String) -> void:
        \\    var control := _focus(path)
        \\    if control == null:
        \\        return
        \\    # Real key events rather than assigning `text`, because a form
        \\    # validates on text_changed and assigning the property emits
        \\    # nothing. The field is emptied first so the result is the text
        \\    # asked for rather than the text appended to whatever was there.
        \\    if control is LineEdit:
        \\        (control as LineEdit).text = ""
        \\    elif control is TextEdit:
        \\        (control as TextEdit).text = ""
        \\    else:
        \\        push_error("godot-cli: " + path + " is a " + control.get_class() + ", not a LineEdit or TextEdit, so there is nowhere for the text to go")
        \\        return
        \\    for i in text.length():
        \\        var down := InputEventKey.new()
        \\        down.unicode = text.unicode_at(i)
        \\        down.pressed = true
        \\        _sent_keys.append([0, true, down.unicode])
        \\        Input.parse_input_event(down)
        \\        var up := InputEventKey.new()
        \\        up.unicode = text.unicode_at(i)
        \\        up.pressed = false
        \\        _sent_keys.append([0, false, up.unicode])
        \\        Input.parse_input_event(up)
        \\
        \\# A 3D scene with no camera draws only the clear colour. Frame what it
        \\# has: a camera on the diagonal, far enough back to fit the bounds of
        \\# every visible node, and a light when there is none. They are added to
        \\# the root, outside the scene, so nothing about the file changes.
        \\func _frame_scene() -> void:
        \\    if root.get_camera_3d() != null:
        \\        return
        \\    var bounds := AABB()
        \\    var found := false
        \\    var lights := 0
        \\    for node in root.find_children("*", "VisualInstance3D", true, false):
        \\        var visual := node as VisualInstance3D
        \\        if not visual.is_visible_in_tree():
        \\            continue
        \\        if visual is Light3D:
        \\            lights += 1
        \\            continue
        \\        var box := visual.global_transform * visual.get_aabb()
        \\        bounds = box if not found else bounds.merge(box)
        \\        found = true
        \\    if not found:
        \\        bounds = AABB(Vector3(-1, -1, -1), Vector3(2, 2, 2))
        \\    var centre := bounds.get_center()
        \\    var radius := maxf(bounds.size.length() * 0.5, 0.5)
        \\    var camera := Camera3D.new()
        \\    camera.name = "GodotCliCamera"
        \\    var distance := radius / sin(deg_to_rad(camera.fov * 0.5)) * 1.1
        \\    root.add_child(camera)
        \\    camera.look_at_from_position(centre + Vector3(1, 0.8, 1).normalized() * distance, centre, Vector3.UP)
        \\    camera.far = maxf(camera.far, distance + radius * 2.0)
        \\    camera.current = true
        \\    if lights == 0:
        \\        var light := DirectionalLight3D.new()
        \\        light.name = "GodotCliLight"
        \\        root.add_child(light)
        \\        light.look_at_from_position(centre + Vector3(0.4, 1, 0.6), centre, Vector3.UP)
        \\    print("godot-cli: no Camera3D, so a temporary one frames ", bounds, " from ", camera.global_position, " and a temporary light" if lights == 0 else "")
        \\
        \\func _mouse_away() -> void:
        \\    var motion := InputEventMouseMotion.new()
        \\    motion.position = AWAY
        \\    motion.global_position = AWAY
        \\    Input.parse_input_event(motion)
        \\
        \\func _tick() -> void:
        \\    _frame += 1
        \\    # Headless reports no window size, so the root viewport sits at
        \\    # 64x64 and a Control laid out for the project's real size ends
        \\    # up outside it. Setting it from _initialize does not survive:
        \\    # the window applies its own size before _ready. Setting it on
        \\    # the first tick sticks, and the layout follows on the next.
        \\    if _frame <= 2 and root.size != VIEWPORT and DisplayServer.get_name() == "headless":
        \\        root.size = VIEWPORT
        \\    # Only the run's own input may reach the game. The desktop pointer
        \\    # crossing the window sends real motion events, and one landing
        \\    # between a click's press and its release cancels the press: a run
        \\    # lost one Button click in five that way. With passthrough the OS
        \\    # sends the window no mouse events. Unfocusable stops the window
        \\    # taking keyboard focus back once the desktop has it; the focus it
        \\    # takes as it opens is _on_window_input's to report. Like the size,
        \\    # these only stick once the window has applied its own settings.
        \\    if _frame == 1 and DisplayServer.get_name() != "headless":
        \\        root.mouse_passthrough = true
        \\        root.unfocusable = true
        \\    if AUTO_CAMERA and _frame == 1:
        \\        _frame_scene()
        \\    for press in PRESSES:
        \\        if _frame == press[1]:
        \\            _action(press[0], true)
        \\        if _frame == press[2] + 1:
        \\            _action(press[0], false)
        \\    for key in KEYS:
        \\        if _frame == key[5]:
        \\            _key(key, true)
        \\        if _frame == key[6] + 1:
        \\            _key(key, false)
        \\    var hovered_now := false
        \\    for hover in HOVERS:
        \\        if _frame == hover[1]:
        \\            _hover(hover[0])
        \\            hovered_now = true
        \\    for click in CLICKS:
        \\        if _frame == click[1]:
        \\            _hovering = ""
        \\    if not hovered_now and _hovering != "":
        \\        _hover(_hovering)
        \\    for entry in FOCUSES:
        \\        if _frame == entry[1]:
        \\            _focus(entry[0])
        \\    for entry in TYPES:
        \\        if _frame == entry[1]:
        \\            _type(entry[0], entry[2])
        \\    for click in CLICKS:
        \\        if _frame == click[1]:
        \\            _click(click[0], true)
        \\        if _frame == click[1] + 1:
        \\            _click(click[0], false)
        \\            if not KEEP_CURSOR:
        \\                _mouse_away()
        \\
    ) catch return error.OutOfMemory;

    const relative = allocator.print("{s}/godot_cli_run.gd", .{options.capture_dir}) catch return error.OutOfMemory;
    const full = std.fs.path.join(allocator, &.{ options.project_root, relative }) catch return error.OutOfMemory;
    const file = std.Io.Dir.cwd().createFile(io, full, .{}) catch return error.Io;
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    writer.interface.writeAll(out.written()) catch return error.Io;
    writer.interface.flush() catch return error.Io;
    return relative;
}

/// A GDScript string literal. The text is a password or an address as often
/// as not, so a quote or a backslash in it must not end the literal early.
fn writeGdStringLiteral(w: *std.Io.Writer, text: []const u8) !void {
    try w.writeAll("\"");
    for (text) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        else => try w.writeByte(c),
    };
    try w.writeAll("\"");
}

fn clearCapture(allocator: std.mem.Allocator, io: std.Io, options: Options) Error!void {
    const dir_path = std.fs.path.join(allocator, &.{ options.project_root, options.capture_dir }) catch return error.OutOfMemory;
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return error.Io;
    defer dir.close(io);
    var stale: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch return error.Io) |entry| {
        if (entry.kind != .file) continue;
        const is_frame = std.mem.startsWith(u8, entry.name, "shot") and std.mem.endsWith(u8, entry.name, ".png");
        if (is_frame or std.mem.endsWith(u8, entry.name, ".wav")) {
            stale.append(allocator, allocator.dupe(u8, entry.name) catch return error.OutOfMemory) catch return error.OutOfMemory;
        }
    }
    for (stale.items) |name| dir.deleteFile(io, name) catch {};
}

fn collectFrames(allocator: std.mem.Allocator, io: std.Io, options: Options, result: *Result) Error!void {
    const dir_path = std.fs.path.join(allocator, &.{ options.project_root, options.capture_dir }) catch return error.OutOfMemory;
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return error.Io;
    defer dir.close(io);

    var frames: std.ArrayList([]const u8) = .empty;
    var wavs: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch return error.Io) |entry| {
        if (entry.kind != .file) continue;
        const name = allocator.dupe(u8, entry.name) catch return error.OutOfMemory;
        if (std.mem.startsWith(u8, name, "shot") and std.mem.endsWith(u8, name, ".png")) {
            frames.append(allocator, name) catch return error.OutOfMemory;
        } else if (std.mem.endsWith(u8, name, ".wav")) {
            wavs.append(allocator, name) catch return error.OutOfMemory;
        }
    }
    result.frames_written = frames.items.len;
    if (frames.items.len == 0) return;

    // Godot zero-pads frame numbers, so the lexicographic maximum is the last.
    var last = frames.items[0];
    for (frames.items[1..]) |name| if (std.mem.order(u8, name, last) == .gt) {
        last = name;
    };
    result.frame = std.fs.path.join(allocator, &.{ dir_path, last }) catch return error.OutOfMemory;

    var keep_names: std.ArrayList([]const u8) = .empty;
    var kept_paths: std.ArrayList([]const u8) = .empty;
    for (options.frames_at) |wanted| {
        const name = allocator.print("shot{d:0>8}.png", .{wanted}) catch return error.OutOfMemory;
        keep_names.append(allocator, name) catch return error.OutOfMemory;
        for (frames.items) |written| if (std.mem.eql(u8, written, name)) {
            kept_paths.append(allocator, std.fs.path.join(allocator, &.{ dir_path, written }) catch return error.OutOfMemory) catch return error.OutOfMemory;
        };
    }
    result.frame_at_paths = kept_paths.items;

    if (!options.keep_frames) {
        for (frames.items) |name| {
            if (std.mem.eql(u8, name, last)) continue;
            var wanted = false;
            for (keep_names.items) |keep| {
                if (std.mem.eql(u8, name, keep)) wanted = true;
            }
            if (wanted) continue;
            dir.deleteFile(io, name) catch {};
        }
        for (wavs.items) |name| dir.deleteFile(io, name) catch {};
    }
}

/// Lines from the log that report an error, each with the indented
/// backtrace lines Godot prints after it. Capped so a runaway loop cannot
/// turn the result into the whole log.
fn errorLines(allocator: std.mem.Allocator, io: std.Io, log_path: []const u8) Error![]const []const u8 {
    const text = std.Io.Dir.cwd().readFileAlloc(io, log_path, allocator, .unlimited) catch return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var in_error = false;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const is_error = std.mem.startsWith(u8, line, "ERROR") or std.mem.startsWith(u8, line, "SCRIPT ERROR") or std.mem.startsWith(u8, line, "USER ERROR") or std.mem.indexOf(u8, line, "SCRIPT ERROR:") != null;
        const is_continuation = in_error and line.len > 0 and (line[0] == ' ' or line[0] == '\t');
        if (is_error or is_continuation) {
            if (out.items.len >= 60) break;
            out.append(allocator, line) catch return error.OutOfMemory;
            in_error = true;
        } else {
            in_error = false;
        }
    }
    return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

/// Lines from the log that report a warning, each with the indented lines
/// Godot prints after it, capped as the errors are.
fn warningLines(allocator: std.mem.Allocator, io: std.Io, log_path: []const u8) Error![]const []const u8 {
    const text = std.Io.Dir.cwd().readFileAlloc(io, log_path, allocator, .unlimited) catch return &.{};
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var in_warning = false;
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const is_warning = isWarningLine(line);
        const is_continuation = in_warning and line.len > 0 and (line[0] == ' ' or line[0] == '\t');
        if (is_warning or is_continuation) {
            if (out.items.len >= 60) break;
            out.append(allocator, line) catch return error.OutOfMemory;
            in_warning = true;
        } else {
            in_warning = false;
        }
    }
    return out.toOwnedSlice(allocator) catch return error.OutOfMemory;
}

/// Whether a log line opens a warning: `WARNING:`, or a script's own
/// `USER WARNING:` or `SCRIPT WARNING:`.
pub fn isWarningLine(line: []const u8) bool {
    return std.mem.startsWith(u8, line, "WARNING") or std.mem.startsWith(u8, line, "USER WARNING") or std.mem.startsWith(u8, line, "SCRIPT WARNING");
}

test "warnings are read from the log with the lines under them" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "godot.log", .data = "hello\nWARNING: res://main.tscn:6 - ext_resource, invalid UID\n   at: load (scene/resources/resource_format_text.cpp:488)\nfine\nERROR: deliberate\nUSER WARNING: mine\n" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &path_buf);
    const log_path = try std.fs.path.join(arena, &.{ path_buf[0..dir_len], "godot.log" });
    const lines = try warningLines(arena, io, log_path);
    try std.testing.expectEqual(@as(usize, 3), lines.len);
    try std.testing.expect(std.mem.startsWith(u8, lines[0], "WARNING: res://main.tscn:6"));
    try std.testing.expectEqualStrings("USER WARNING: mine", lines[2]);
}

fn tail(allocator: std.mem.Allocator, text: []const u8, max_lines: usize) Error![]const u8 {
    const trimmed = std.mem.trimEnd(u8, text, "\n");
    if (trimmed.len == 0) return "";
    var count: usize = 0;
    var index = trimmed.len;
    while (index > 0) : (index -= 1) {
        if (trimmed[index - 1] == '\n') {
            count += 1;
            if (count == max_lines) return allocator.dupe(u8, trimmed[index..]) catch return error.OutOfMemory;
        }
    }
    return allocator.dupe(u8, trimmed) catch return error.OutOfMemory;
}

test "error lines carry their backtrace and stop at the next plain line" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "godot.log", .data = "hello\nSCRIPT ERROR: Invalid access to property 'x'.\n   at: _ready (res://main.gd:4)\nfine again\nERROR: deliberate\n" });
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &path_buf);
    const dir_path = path_buf[0..dir_len];
    const log_path = try std.fs.path.join(arena, &.{ dir_path, "godot.log" });

    const lines = try errorLines(arena, io, log_path);
    try std.testing.expectEqual(@as(usize, 3), lines.len);
    try std.testing.expect(std.mem.startsWith(u8, lines[0], "SCRIPT ERROR"));
    try std.testing.expect(std.mem.startsWith(u8, lines[1], "   at:"));
    try std.testing.expectEqualStrings("ERROR: deliberate", lines[2]);
}

test "press syntax" {
    const range = parsePress("move_right@10..40").?;
    try std.testing.expectEqualStrings("move_right", range.action);
    try std.testing.expectEqual(@as(u32, 10), range.start);
    try std.testing.expectEqual(@as(u32, 40), range.end);
    const single = parsePress("ui_accept@5").?;
    try std.testing.expectEqual(single.start, single.end);
    try std.testing.expect(parsePress("nope") == null);
    try std.testing.expect(parsePress("x@0") == null);
    try std.testing.expect(parsePress("x@9..3") == null);
}

test "click syntax" {
    const click = parseClick("/root/Main/HUD/PauseButton@20").?;
    try std.testing.expectEqualStrings("/root/Main/HUD/PauseButton", click.node_path);
    try std.testing.expectEqual(@as(u32, 20), click.frame);
    try std.testing.expect(parseClick("@3") == null);
    try std.testing.expect(parseClick("/root/X") == null);
}

test "tail keeps the last lines" {
    const allocator = std.testing.allocator;
    const text = try tail(allocator, "a\nb\nc\nd\n", 2);
    defer allocator.free(text);
    try std.testing.expectEqualStrings("c\nd", text);
}

test "the driver script moves the cursor off the node after a click, unless it is kept" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "cap");
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &path_buf);
    const root = path_buf[0..dir_len];

    var options = Options{
        .project_root = root,
        .scene = "main.tscn",
        .capture_dir = "cap",
        .clicks = &.{.{ .node_path = "/root/Main/Play", .frame = 20 }},
    };
    const relative = try writeDriverScript(arena, io, options);
    const script_path = try std.fs.path.join(arena, &.{ root, relative });
    const moved = try std.Io.Dir.cwd().readFileAlloc(io, script_path, arena, .unlimited);
    try std.testing.expect(std.mem.indexOf(u8, moved, "res://main.tscn") != null);
    try std.testing.expect(std.mem.indexOf(u8, moved, "const KEEP_CURSOR := false") != null);
    try std.testing.expect(std.mem.indexOf(u8, moved, "const AWAY := Vector2(-10000, -10000)") != null);
    // The move happens after the release, not with the press, or the click
    // would land on nothing.
    const away_call = std.mem.indexOf(u8, moved, "            if not KEEP_CURSOR:\n                _mouse_away()").?;
    const release = std.mem.indexOf(u8, moved, "_click(click[0], false)").?;
    try std.testing.expect(away_call > release);

    // change_scene_to_file removes `current_scene` and nothing else, so a
    // driver that never sets it leaves the old screen in the tree: a sign-in
    // that lands on the next screen draws both at once. A trial read that as
    // a capture artifact and called the transition verified.
    const add_child = std.mem.indexOf(u8, moved, "root.add_child(instance)").?;
    const set_current = std.mem.indexOf(u8, moved, "current_scene = instance").?;
    try std.testing.expect(add_child < set_current);

    // The scene is loaded from _initialize, never from _init: _init runs
    // before Godot registers autoloads, so a scene whose script names one
    // fails to compile and nothing runs at all.
    try std.testing.expect(std.mem.indexOf(u8, moved, "func _initialize() -> void:") != null);
    try std.testing.expect(std.mem.indexOf(u8, moved, "func _init() -> void:") == null);
    try std.testing.expect(std.mem.indexOf(u8, moved, "load(SCENE)").? > std.mem.indexOf(u8, moved, "func _initialize").?);

    options.keep_cursor = true;
    _ = try writeDriverScript(arena, io, options);
    const kept = try std.Io.Dir.cwd().readFileAlloc(io, script_path, arena, .unlimited);
    try std.testing.expect(std.mem.indexOf(u8, kept, "const KEEP_CURSOR := true") != null);
}

test "the command line pins the frame rate, so a frame number means the same thing in both modes" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // A click at frame 20 of a 40-frame run only happens if 40 iterations
    // are 40 frames. Godot ties physics to the wall clock unless told not
    // to, and only --write-movie (windowed) forces that for us.
    const headless = try buildArgv(arena, .{
        .project_root = ".",
        .headless = true,
        .physics_fps = 60,
    }, "godot", "cap/driver.gd", "cap/shot.png", "cap/godot.log", "40");
    const fixed = indexOfArg(headless, "--fixed-fps").?;
    try std.testing.expectEqualStrings("60", headless[fixed + 1]);
    try std.testing.expect(indexOfArg(headless, "--write-movie") == null);

    // A project that ticks at 30 counts frames at 30, rather than being run
    // at a fixed 60 that drifts two iterations to its every physics step.
    const slow = try buildArgv(arena, .{
        .project_root = ".",
        .physics_fps = 30,
        .resolution = "1920x1080",
    }, "godot", null, "cap/shot.png", "cap/godot.log", "40");
    try std.testing.expectEqualStrings("30", slow[indexOfArg(slow, "--fixed-fps").? + 1]);
    try std.testing.expect(indexOfArg(slow, "--write-movie") != null);
}

fn indexOfArg(argv: []const []const u8, flag: []const u8) ?usize {
    for (argv, 0..) |arg, i| if (std.mem.eql(u8, arg, flag)) return i;
    return null;
}

test "the driver script puts the project's viewport size back under headless" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "cap");
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &path_buf);
    const root = path_buf[0..dir_len];

    const relative = try writeDriverScript(arena, io, .{
        .project_root = root,
        .scene = "main.tscn",
        .capture_dir = "cap",
        .resolution = "1920x1080",
        .clicks = &.{.{ .node_path = "/root/Main/Play", .frame = 20 }},
    });
    const script = try std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ root, relative }), arena, .unlimited);

    // The headless display server reports no window size, which leaves the
    // root viewport at 64x64: every Control lands in that corner and a click
    // aimed at the layout the project describes reaches nothing.
    try std.testing.expect(std.mem.indexOf(u8, script, "const VIEWPORT := Vector2i(1920, 1080)") != null);
    const restore = std.mem.indexOf(u8, script, "root.size = VIEWPORT").?;
    // Only headless: a windowed run already has the size and setting it
    // would fight the window.
    try std.testing.expect(std.mem.indexOf(u8, script[0..restore], "DisplayServer.get_name() == \"headless\"") != null);
    // Before the first click, or the click is computed against 64x64.
    try std.testing.expect(restore < std.mem.indexOf(u8, script, "_click(click[0], true)").?);
    // From _tick, not _initialize: the window applies its own size before
    // _ready, so a size set during _initialize does not survive.
    try std.testing.expect(restore > std.mem.indexOf(u8, script, "func _tick() -> void:").?);
}

test "typing syntax survives an address and a password" {
    // The frame sits between the last @ of the target and the first = of the
    // text, so neither an email nor an = in a password breaks the parse.
    const email = parseTypeText("/root/Main/%Email@10=someone@example.com").?;
    try std.testing.expectEqualStrings("/root/Main/%Email", email.node_path);
    try std.testing.expectEqual(@as(u32, 10), email.frame);
    try std.testing.expectEqualStrings("someone@example.com", email.text);

    const password = parseTypeText("/root/Main/%Password@14=p=ss@w0rd").?;
    try std.testing.expectEqualStrings("/root/Main/%Password", password.node_path);
    try std.testing.expectEqualStrings("p=ss@w0rd", password.text);

    // Emptying a field is a thing worth being able to ask for.
    try std.testing.expectEqualStrings("", parseTypeText("/root/Main/%Email@3=").?.text);

    try std.testing.expect(parseTypeText("/root/Main/%Email@10") == null);
    try std.testing.expect(parseTypeText("/root/Main/%Email=text") == null);
    try std.testing.expect(parseTypeText("/root/Main/%Email@0=text") == null);
    try std.testing.expect(parseTypeText("@10=text") == null);

    const focus = parseFocus("/root/Main/%Email@7").?;
    try std.testing.expectEqualStrings("/root/Main/%Email", focus.node_path);
    try std.testing.expectEqual(@as(u32, 7), focus.frame);
}

test "the driver types with real keys, into an emptied field, after focusing it" {
    const allocator = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "cap");
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &path_buf);
    const root = path_buf[0..dir_len];

    const relative = try writeDriverScript(arena, io, .{
        .project_root = root,
        .scene = "signin.tscn",
        .capture_dir = "cap",
        .types = &.{.{ .node_path = "/root/Main/%Email", .frame = 10, .text = "a\"b\\c" }},
    });
    const script = try std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ root, relative }), arena, .unlimited);

    // A quote or a backslash in a password must not end the GDScript literal.
    try std.testing.expect(std.mem.indexOf(u8, script, "[\"/root/Main/%Email\", 10, \"a\\\"b\\\\c\"]") != null);

    // Assigning `text` emits nothing, and a validating form runs on
    // text_changed, so the text goes in as key events.
    try std.testing.expect(std.mem.indexOf(u8, script, "InputEventKey.new()") != null);

    // Asserted inside _type's own body, so an anchor that merely happens to
    // sit earlier in the file cannot satisfy it.
    const body_start = std.mem.indexOf(u8, script, "func _type(path: String, text: String) -> void:").?;
    const body = script[body_start..std.mem.indexOfPos(u8, script, body_start + 1, "\nfunc ").?];

    const focus_call = std.mem.indexOf(u8, body, "_focus(path)").?;
    const guard = std.mem.indexOf(u8, body, "if control == null:").?;
    const clear = std.mem.indexOf(u8, body, "(control as LineEdit).text = \"\"").?;
    const keys = std.mem.indexOf(u8, body, "down.unicode = text.unicode_at(i)").?;

    // Focus first and bail if it did not take, or the keys land on whatever
    // was focused before -- silently typing into the wrong field.
    try std.testing.expect(focus_call < guard);
    try std.testing.expect(guard < clear);
    // Empty before typing, so the result is the text asked for rather than
    // the text appended to a default.
    try std.testing.expect(clear < keys);
}

/// Whether `scene` is 3D with no camera: some node descends from Node3D, and
/// no Camera3D (or subclass) is in it or in any scene it instances. Such a
/// scene renders only the clear colour, and a run of it passes all the same;
/// trials 31 to 34 each had to work out why their frame was grey. `scene` is
/// a res:// path, a uid://, or a path relative to the project root. False when
/// the scene cannot be read, since this only ever adds a note.
pub fn isCameralessScene3D(allocator: std.mem.Allocator, io: std.Io, project_root: []const u8, scene: []const u8) bool {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var cache: ?uid_cache.Cache = null;
    if (std.mem.startsWith(u8, scene, "uid://")) {
        const cache_path = uid_cache.defaultCachePath(arena, project_root) catch return false;
        cache = uid_cache.loadFromFile(arena, io, cache_path) catch return false;
    }
    var found: SceneCameras = .{};
    var visited: std.StringHashMapUnmanaged(void) = .empty;
    walkSceneCameras(arena, io, project_root, if (cache) |*c| c else null, scene, &visited, &found, 0);
    return found.readable and found.has_3d and !found.has_camera;
}

const SceneCameras = struct {
    readable: bool = false,
    has_3d: bool = false,
    has_camera: bool = false,
};

fn walkSceneCameras(
    arena: std.mem.Allocator,
    io: std.Io,
    project_root: []const u8,
    cache: ?*const uid_cache.Cache,
    scene: []const u8,
    visited: *std.StringHashMapUnmanaged(void),
    found: *SceneCameras,
    depth: usize,
) void {
    if (depth > 16 or found.has_camera) return;
    const res_path = if (std.mem.startsWith(u8, scene, "uid://"))
        ((cache orelse return).pathForId(resource_uid.textToId(scene)) orelse return)
    else
        scene;
    const relative = if (std.mem.startsWith(u8, res_path, "res://")) res_path["res://".len..] else res_path;
    const fs_path = std.fs.path.join(arena, &.{ project_root, relative }) catch return;
    if ((visited.getOrPut(arena, fs_path) catch return).found_existing) return;
    const doc = document.parseFile(arena, io, fs_path) catch return;
    if (depth == 0) found.readable = true;
    const list = node_tree.collectNodes(arena, &doc) catch return;
    for (list.nodes) |*node| {
        if (node.node_type.len != 0) {
            if (class_info.descendsFrom(node.node_type, "Camera3D")) found.has_camera = true;
            if (class_info.descendsFrom(node.node_type, "Node3D")) found.has_3d = true;
        }
        if (node.instance_path) |instance| walkSceneCameras(arena, io, project_root, cache, instance, visited, found, depth + 1);
    }
}

test "a 3D scene with no camera, in it or in what it instances, is flagged" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    // Godot-saved: a Node3D level instancing sample.tscn, with no camera anywhere.
    try std.testing.expect(isCameralessScene3D(allocator, io, "test_fixtures/project", "res://multi_ext_godot_saved.tscn"));

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = root_buf[0..try tmp.dir.realPath(io, &root_buf)];
    // The camera lives in an instanced scene: not flagged.
    try tmp.dir.writeFile(io, .{ .sub_path = "rig.tscn", .data = "[gd_scene format=3]\n\n[node name=\"Rig\" type=\"Node3D\"]\n\n[node name=\"Cam\" type=\"Camera3D\" parent=\".\"]\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "level.tscn", .data = "[gd_scene format=3]\n\n[ext_resource type=\"PackedScene\" path=\"res://rig.tscn\" id=\"1_rig\"]\n\n[node name=\"Level\" type=\"Node3D\"]\n\n[node name=\"Rig\" parent=\".\" instance=ExtResource(\"1_rig\")]\n" });
    try std.testing.expect(!isCameralessScene3D(allocator, io, root, "res://level.tscn"));
    // A 2D scene is never flagged, and neither is one that cannot be read.
    try tmp.dir.writeFile(io, .{ .sub_path = "flat.tscn", .data = "[gd_scene format=3]\n\n[node name=\"Flat\" type=\"Node2D\"]\n" });
    try std.testing.expect(!isCameralessScene3D(allocator, io, root, "flat.tscn"));
    try std.testing.expect(!isCameralessScene3D(allocator, io, root, "res://missing.tscn"));
}

test "a camera-less 3D run gets a temporary camera from the driver, and only then" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "cap");
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const root = path_buf[0..try tmp.dir.realPath(io, &path_buf)];

    const framed = try writeDriverScript(arena, io, .{ .project_root = root, .scene = "level.tscn", .capture_dir = "cap", .auto_camera = true });
    const script = try std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ root, framed }), arena, .unlimited);
    try std.testing.expect(std.mem.indexOf(u8, script, "const AUTO_CAMERA := true") != null);
    // It adds to the root, never to the scene, so nothing it adds is saved,
    // and it stands down when the scene does have a camera.
    try std.testing.expect(std.mem.indexOf(u8, script, "root.add_child(camera)") != null);
    try std.testing.expect(std.mem.indexOf(u8, script, "if root.get_camera_3d() != null:") != null);

    const plain = try writeDriverScript(arena, io, .{ .project_root = root, .scene = "level.tscn", .capture_dir = "cap", .presses = &.{.{ .action = "jump", .start = 1, .end = 2 }} });
    const plain_script = try std.Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ root, plain }), arena, .unlimited);
    try std.testing.expect(std.mem.indexOf(u8, plain_script, "const AUTO_CAMERA := false") != null);
}

test "key syntax" {
    const lookup = struct {
        fn f(name: []const u8) ?i32 {
            if (std.ascii.eqlIgnoreCase(name, "enter")) return 4194309;
            if (name.len == 1) return @intCast(std.ascii.toUpper(name[0]));
            return null;
        }
    }.f;
    const enter = parseKey("enter@20", &lookup).?;
    try std.testing.expectEqual(@as(i32, 4194309), enter.keycode);
    try std.testing.expectEqual(@as(u32, 20), enter.start);
    try std.testing.expectEqual(@as(u32, 20), enter.end);
    const save = parseKey("ctrl+shift+s@10..12", &lookup).?;
    try std.testing.expect(save.ctrl and save.shift and !save.alt);
    try std.testing.expectEqual(@as(i32, 'S'), save.keycode);
    try std.testing.expectEqual(@as(u32, 12), save.end);
    try std.testing.expect(parseKey("hyper+s@10", &lookup) == null);
    try std.testing.expect(parseKey("nokey@10", &lookup) == null);
    try std.testing.expect(parseKey("enter", &lookup) == null);
    try std.testing.expect(parseKey("enter@0", &lookup) == null);
}
