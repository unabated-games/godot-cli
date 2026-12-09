const std = @import("std");

const help = @import("help.zig");
const json_input = @import("json_input.zig");
const parser = @import("parser.zig");
const spec = @import("spec.zig");
const emit = @import("../output/emit.zig");
const scene_resources = @import("../godot/scene_resources.zig");
const error_details = @import("../godot/error_details.zig");
const write_notes = @import("../godot/write_notes.zig");

pub const App = struct {
    root: *const spec.CommandSpec,
    io: std.Io,
    allocator: std.mem.Allocator,
    /// Process environment. Defaults to empty so tests and embedders that do
    /// not care about env-based configuration can construct an `App` directly.
    environ: std.process.Environ = .empty,

    pub fn run(self: *const App, args: []const []const u8) spec.ExitCode {
        var stdout_buffer: [16 * 1024]u8 = undefined;
        var stderr_buffer: [4096]u8 = undefined;

        var invocation = self.loadInvocation(args) catch |err| {
            var failure = emit.failureFromError(err);
            // The parser records which option or command was at fault; without
            // this the answer names neither, which is hard to notice at all in
            // a piped --json workflow.
            if (error_details.takeJson(self.allocator) catch null) |details| {
                failure.details = .{ .object = details };
            }
            var path_buf: [8][]const u8 = undefined;
            const cli_args = if (args.len > 1) args[1..] else @as([]const []const u8, &.{});
            const path = parser.commandPathForError(self.root, cli_args, &path_buf);
            emit.emitFailure(self.allocator, self.io, &stdout_buffer, &stderr_buffer, true, path, failure) catch {};
            return spec.ExitCode.fromError(err);
        };
        defer invocation.deinit(self.allocator);

        const inv = invocation;

        if (inv.global.version) {
            emit.emitVersion(self.io, &stdout_buffer, inv.global.json_output) catch {};
            return .success;
        }

        if (inv.global.help and inv.path.len == 0) {
            var stdout_file_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), self.io, &stdout_buffer);
            help.printRootHelp(&stdout_file_writer.interface, self.root) catch {};
            stdout_file_writer.interface.flush() catch {};
            return .success;
        }

        if (inv.path.len == 0) {
            const failure = emit.Failure{
                .kind = "usage",
                .message = "missing command; run with --help",
            };
            emit.emitFailure(self.allocator, self.io, &stdout_buffer, &stderr_buffer, inv.global.json_output, &.{}, failure) catch {};
            return .usage;
        }

        if (std.mem.eql(u8, inv.path[0], "help")) {
            if (inv.positionals.len == 0) {
                var stdout_file_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), self.io, &stdout_buffer);
                help.printRootHelp(&stdout_file_writer.interface, self.root) catch {};
                stdout_file_writer.interface.flush() catch {};
                return .success;
            }

            // `help "uid cache list"` arrives as one argument from a shell
            // that does not split a variable; read it as the words it holds.
            var help_path: std.ArrayList([]const u8) = .empty;
            defer help_path.deinit(self.allocator);
            for (inv.positionals) |positional| {
                var words = std.mem.tokenizeScalar(u8, positional, ' ');
                while (words.next()) |word| help_path.append(self.allocator, word) catch {};
            }
            var stdout_file_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), self.io, &stdout_buffer);
            help.printCommandHelp(self.allocator, &stdout_file_writer.interface, self.root, help_path.items) catch |err| {
                const failure: emit.Failure = switch (err) {
                    error.UnknownCommand => .{
                        .kind = "unknown_command",
                        .message = "unknown command",
                    },
                    else => .{
                        .kind = "io",
                        .message = "failed to render help",
                    },
                };
                emit.emitFailure(self.allocator, self.io, &stdout_buffer, &stderr_buffer, inv.global.json_output, inv.positionals, failure) catch {};
                return switch (err) {
                    error.UnknownCommand => .usage,
                    else => .failure,
                };
            };
            stdout_file_writer.interface.flush() catch {};
            return .success;
        }

        const command = help.findCommand(self.root, inv.path) orelse {
            const failure = emit.Failure{
                .kind = "unknown_command",
                .message = "unknown command",
            };
            emit.emitFailure(self.allocator, self.io, &stdout_buffer, &stderr_buffer, inv.global.json_output, inv.path, failure) catch {};
            return .usage;
        };

        // A group left holding a word that is none of its subcommands was
        // asked for a command that does not exist. Printing the group's help
        // and exiting 0 read as success, and a trial took a missing
        // `scene node move` for a working one.
        if (command.handler == null and command.children.len > 0 and inv.positionals.len > 0) {
            var names: std.ArrayList(u8) = .empty;
            for (command.children, 0..) |child, i| {
                if (i > 0) names.appendSlice(self.allocator, ", ") catch {};
                names.appendSlice(self.allocator, child.name) catch {};
            }
            const failure = emit.Failure{
                .kind = "unknown_command",
                .message = self.allocator.print("{s} has no subcommand {s}; it has: {s}", .{ std.mem.join(self.allocator, " ", inv.path) catch "this command", inv.positionals[0], names.items }) catch "unknown command",
            };
            emit.emitFailure(self.allocator, self.io, &stdout_buffer, &stderr_buffer, inv.global.json_output, inv.path, failure) catch {};
            return .usage;
        }

        if (inv.global.help) {
            var stdout_file_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), self.io, &stdout_buffer);
            help.printCommandHelp(self.allocator, &stdout_file_writer.interface, self.root, inv.path) catch |err| {
                const failure: emit.Failure = switch (err) {
                    error.UnknownCommand => .{
                        .kind = "unknown_command",
                        .message = "unknown command",
                    },
                    else => .{
                        .kind = "io",
                        .message = "failed to render help",
                    },
                };
                emit.emitFailure(self.allocator, self.io, &stdout_buffer, &stderr_buffer, inv.global.json_output, inv.path, failure) catch {};
                return switch (err) {
                    error.UnknownCommand => .usage,
                    else => .failure,
                };
            };
            stdout_file_writer.interface.flush() catch {};
            return .success;
        }

        const handler = command.handler orelse {
            var stdout_file_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), self.io, &stdout_buffer);
            help.printCommandHelp(self.allocator, &stdout_file_writer.interface, self.root, inv.path) catch {};
            stdout_file_writer.interface.flush() catch {};
            return .success;
        };

        const ctx: *anyopaque = @ptrCast(@constCast(self));
        const result = runHandler(self, command, handler, ctx, &inv) catch |err| {
            const failure = failureFromHandlerError(self.allocator, err);
            emit.emitFailure(self.allocator, self.io, &stdout_buffer, &stderr_buffer, inv.global.json_output, inv.path, failure) catch {};
            return .failure;
        };

        emit.emitSuccess(self.allocator, self.io, &stdout_buffer, inv.global.json_output, inv.path, result) catch {};
        return result.exit_code orelse .success;
    }

    pub fn invoke(self: *const App, argv: []const []const u8, json_output: bool) anyerror!spec.Result {
        // Not freed: handlers borrow option strings into their results (the
        // MCP trial saw `scene set-property` return freed bytes), and every
        // caller hands `invoke` an arena that is reset when the call is over.
        var invocation = try parser.parseArgv(self.allocator, self.root, argv);
        invocation.global.json_output = json_output;

        if (invocation.path.len == 0) return error.Usage;

        const command = help.findCommand(self.root, invocation.path) orelse return error.UnknownCommand;
        const handler = command.handler orelse return error.Usage;

        const ctx: *anyopaque = @ptrCast(@constCast(self));
        return runHandler(self, command, handler, ctx, &invocation);
    }

    /// Every handler call, from the command line, a batch step, or MCP: a
    /// write given --snapshot copies its file first, exactly once.
    fn runHandler(self: *const App, command: *const spec.CommandSpec, handler: spec.CommandHandler, ctx: *anyopaque, inv: *const spec.Invocation) anyerror!spec.Result {
        write_notes.reset();
        try @import("../commands/scene.zig").snapshotBeforeWrite(self, command, inv);
        var result = handler(ctx, inv) catch |err| {
            // A handler that finds its file argument missing says only that
            // the call is incomplete; name the argument, as the failure's
            // message promises details do.
            if (err == error.Usage and !error_details.pending()) {
                for (command.positionals, 0..) |positional, index| {
                    if (!positional.required or index < inv.positionals.len) continue;
                    error_details.record(.{
                        .field = positional.name,
                        .hint = std.fmt.allocPrint(self.allocator, "<{s}> is missing: {s}. It goes before the options, as the usage line of --help shows", .{ positional.name, positional.description }) catch null,
                    });
                    break;
                }
            }
            return err;
        };
        const notes = write_notes.take();
        if (notes.len > 0) {
            result.messages = try std.mem.concat(self.allocator, []const u8, &.{ result.messages, notes });
        }
        return result;
    }

    fn loadInvocation(self: *const App, args: []const []const u8) spec.CliError!spec.Invocation {
        const cli_args = if (args.len > 1) args[1..] else @as([]const []const u8, &.{});
        var index: usize = 0;

        while (index < cli_args.len) : (index += 1) {
            const arg = cli_args[index];
            if (std.mem.eql(u8, arg, "--request")) {
                index += 1;
                if (index >= cli_args.len) return error.Usage;
                var inv = try json_input.invocationFromRequest(
                    self.allocator,
                    self.root,
                    try json_input.parseJsonSlice(self.allocator, cli_args[index]),
                );
                mergeLeadingGlobalFlags(cli_args[0 .. index - 1], &inv.global);
                return inv;
            }
            if (std.mem.eql(u8, arg, "--request-file")) {
                index += 1;
                if (index >= cli_args.len) return error.Usage;
                const text = try readFile(self.allocator, self.io, cli_args[index]);
                var inv = try json_input.invocationFromRequest(
                    self.allocator,
                    self.root,
                    try json_input.parseJsonSlice(self.allocator, text),
                );
                mergeLeadingGlobalFlags(cli_args[0 .. index - 1], &inv.global);
                return inv;
            }
            if (std.mem.eql(u8, arg, "--request-stdin")) {
                const text = try readStdin(self.allocator, self.io);
                var inv = try json_input.invocationFromRequest(
                    self.allocator,
                    self.root,
                    try json_input.parseJsonSlice(self.allocator, text),
                );
                mergeLeadingGlobalFlags(cli_args[0..index], &inv.global);
                return inv;
            }
        }

        return parser.parseArgv(self.allocator, self.root, cli_args);
    }
};

/// Turn a handler error into the failure envelope an agent can act on: the
/// duplicate-id, missing-file, node, and patch-field errors carry the details
/// the handler recorded in the side channel. Shared by `run`, `batch`, and the
/// MCP server so every entry point reports the same thing.
pub fn failureFromHandlerError(allocator: std.mem.Allocator, err: anyerror) emit.Failure {
    var failure = emit.Failure{
        .kind = "command_failed",
        .message = @errorName(err),
    };
    if (std.mem.eql(u8, @errorName(err), "DuplicateResourceId") or
        std.mem.eql(u8, @errorName(err), "DuplicateExtPath"))
    {
        if (scene_resources.conflictDetailsJson(allocator) catch null) |conflict| {
            var details = conflict;
            // The op that hit it recorded which option fixes it; without this
            // the failure names the colliding id and nothing else.
            if (error_details.takeJson(allocator) catch null) |context| {
                var it = context.iterator();
                while (it.next()) |entry| {
                    if (details.get(entry.key_ptr.*) != null) continue;
                    details.put(allocator, entry.key_ptr.*, entry.value_ptr.*) catch {};
                }
            }
            failure.kind = @errorName(err);
            failure.message = if (std.mem.eql(u8, @errorName(err), "DuplicateResourceId"))
                "scene resource id already exists in file"
            else
                "ext_resource path already exists in file";
            failure.details = .{ .object = details };
        }
    }
    // Field and value errors from patches and intents carry the
    // context an agent needs to fix its own document.
    const name = @errorName(err);
    if (std.mem.eql(u8, name, "FileNotFound") or std.mem.eql(u8, name, "Io") or std.mem.eql(u8, name, "AccessDenied")) {
        if (error_details.takeJson(allocator) catch null) |details| {
            failure.kind = "io";
            failure.message = "could not read or write a file";
            failure.details = .{ .object = details };
        }
    }
    const mapped = [_]struct { err: []const u8, kind: []const u8, message: []const u8 }{
        .{ .err = "InvalidIntent", .kind = "invalid_intent", .message = "intent step is malformed" },
        .{ .err = "InvalidPatch", .kind = "invalid_patch", .message = "patch op is malformed" },
        .{ .err = "UnknownPatchOp", .kind = "unknown_patch_op", .message = "no patch op with that name" },
        .{ .err = "ManifestNotFound", .kind = "catalog_manifest", .message = "no catalog manifest to update; run catalog add without --update" },
        .{ .err = "ManifestExists", .kind = "catalog_manifest", .message = "a catalog manifest already exists; pass --update to change it" },
        .{ .err = "UnknownJoypadButton", .kind = "unknown_joypad_button", .message = "no joypad button with that name" },
        .{ .err = "UnknownJoypadAxis", .kind = "unknown_joypad_axis", .message = "no joypad axis with that name" },
        .{ .err = "UnknownMouseButton", .kind = "unknown_mouse_button", .message = "no mouse button with that name" },
        .{ .err = "HeaderAttribute", .kind = "header_attribute", .message = "that name is a section header attribute, not a property" },
        .{ .err = "InvalidEvent", .kind = "invalid_event", .message = "no input event type with that name" },
        .{ .err = "UnknownKey", .kind = "unknown_key", .message = "no key with that name" },
        .{ .err = "NoUidRecorded", .kind = "no_uid_recorded", .message = "the file records no UID" },
        .{ .err = "InvalidPath", .kind = "invalid_path", .message = "the path is not one this command can use" },
        .{ .err = "ResaveOverSource", .kind = "resave_over_source", .message = "project resave writes a copy, never over the file it reads" },
        .{ .err = "UidCacheMissing", .kind = "uid_cache_missing", .message = "the project has no uid cache yet" },
        .{ .err = "ExportUnknownPlatform", .kind = "unknown_platform", .message = "no export platform with that name" },
        .{ .err = "ExportUnknownOption", .kind = "unknown_option", .message = "the platform has no export option with that name" },
        .{ .err = "ExportInvalidValue", .kind = "invalid_value", .message = "the value is not one this export setting takes" },
        .{ .err = "ExportPresetNotFound", .kind = "preset_not_found", .message = "no export preset with that name" },
        .{ .err = "ExportUnknownField", .kind = "unknown_field", .message = "the intent has a field export presets do not take" },
        .{ .err = "ExportDuplicateName", .kind = "duplicate_name", .message = "another export preset already has that name" },
        .{ .err = "NoMainScene", .kind = "no_main_scene", .message = "the project has no main scene to run" },
        .{ .err = "InvalidFormat", .kind = "unparseable_file", .message = "the file is not in a form godot-cli can parse" },
        .{ .err = "ChildIndexOutOfRange", .kind = "child_index_out_of_range", .message = "the parent does not have a child at that index" },
        .{ .err = "Usage", .kind = "usage", .message = "the options given do not fit together or are incomplete; details name the one at fault" },
        .{ .err = "BinaryResourceUnreadable", .kind = "binary_resource_unreadable", .message = "the binary resource's header could not be read" },
        .{ .err = "DestinationExists", .kind = "destination_exists", .message = "something is already at the destination path; nothing was moved" },
        .{ .err = "ChildNotInInstance", .kind = "child_not_in_instance", .message = "the instanced scene has no node at that path" },
        .{ .err = "SourceNotFound", .kind = "source_not_found", .message = "nothing at the path to move" },
    };
    for (mapped) |entry| if (std.mem.eql(u8, name, entry.err)) {
        failure.kind = entry.kind;
        failure.message = entry.message;
        if (error_details.takeJson(allocator) catch null) |details| failure.details = .{ .object = details };
    };
    if (std.mem.eql(u8, name, "UnknownRecipe")) {
        failure.kind = "unknown_recipe";
        failure.message = "no intent recipe with that name";
        if (error_details.takeJson(allocator) catch null) |details| {
            failure.details = .{ .object = details };
        }
    }
    // Corrupt comes only from the UID cache parser, and the command that hit
    // it names a project rather than that file.
    if (std.mem.eql(u8, name, "Corrupt")) {
        failure.kind = "uid_cache_unreadable";
        failure.message = "the project's UID cache could not be read";
        if (error_details.takeJson(allocator) catch null) |details| {
            failure.details = .{ .object = details };
        }
    }
    if (std.mem.eql(u8, name, "NodeNotFound")) {
        if (error_details.takeJson(allocator) catch null) |details| {
            failure.kind = "node_not_found";
            failure.message = "no such node in this scene file";
            failure.details = .{ .object = details };
        }
    }
    // Only with details: a bare one of these keeps the kind it always had.
    if (std.mem.eql(u8, name, "DuplicateNodeName") or std.mem.eql(u8, name, "ParentNotFound")) {
        if (error_details.takeJson(allocator) catch null) |details| {
            const duplicate = std.mem.eql(u8, name, "DuplicateNodeName");
            failure.kind = if (duplicate) "duplicate_node_name" else "parent_not_found";
            failure.message = if (duplicate) "the parent already has a node with that name" else "no node at the parent path";
            failure.details = .{ .object = details };
        }
    }
    if (std.mem.eql(u8, name, "InvalidPropertyValue") or
        std.mem.eql(u8, name, "MissingPatchField") or
        std.mem.eql(u8, name, "MissingIntentField"))
    {
        failure.kind = if (std.mem.eql(u8, name, "InvalidPropertyValue")) "invalid_property_value" else "missing_field";
        failure.message = if (std.mem.eql(u8, name, "InvalidPropertyValue"))
            "property value is not valid Variant text"
        else
            "required field is missing";
        if (error_details.takeJson(allocator) catch null) |details| {
            failure.details = .{ .object = details };
        }
    }
    return failure;
}

fn mergeLeadingGlobalFlags(args: []const []const u8, global: *spec.GlobalOptions) void {
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) global.help = true;
        if (std.mem.eql(u8, arg, "--version")) global.version = true;
        if (std.mem.eql(u8, arg, "--json")) global.json_output = true;
        if (std.mem.eql(u8, arg, "-v") or std.mem.eql(u8, arg, "--verbose")) global.verbose = true;
    }
}

fn readFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) spec.CliError![]u8 {
    const dir = std.Io.Dir.cwd();
    return dir.readFileAlloc(io, path, allocator, .unlimited) catch return error.Io;
}

fn readStdin(allocator: std.mem.Allocator, io: std.Io) spec.CliError![]u8 {
    const stdin = std.Io.File.stdin();
    var buffer: [4096]u8 = undefined;
    var file_reader = stdin.reader(io, &buffer);
    return file_reader.interface.allocRemainingAlignedSentinel(allocator, .unlimited, .of(u8), null) catch |err| switch (err) {
        error.ReadFailed => return error.Io,
        error.OutOfMemory => return error.OutOfMemory,
        error.StreamTooLong => return error.Io,
    };
}
