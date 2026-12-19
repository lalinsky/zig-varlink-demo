const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const varlink = @import("varlink");

const log = std.log.scoped(.server);

pub const default_socket_path = "/tmp/org.example.demo.sock";

const max_count = 100;

const interfaces = [_]struct { name: []const u8, description: []const u8 }{
    .{ .name = "org.varlink.service", .description = @embedFile("org.varlink.service.varlink") },
    .{ .name = "org.example.demo", .description = @embedFile("org.example.demo.varlink") },
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const path = if (args.len > 1) args[1] else default_socket_path;

    // Remove the socket left behind by a previous run.
    Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => |e| return e,
    };

    const address = try Io.net.UnixAddress.init(path);
    var server = try address.listen(io, .{});
    defer server.deinit(io);
    log.info("listening on unix:{s}", .{path});

    var connections: Io.Group = .init;
    defer connections.cancel(io);

    while (true) {
        const stream = try server.accept(io);
        connections.concurrent(io, serve, .{ io, init.gpa, stream }) catch {
            // No way to run it concurrently, so serve it before accepting the next one.
            try serve(io, init.gpa, stream);
        };
    }
}

/// Handles one client connection until the client disconnects.
fn serve(io: Io, gpa: Allocator, stream: Io.net.Stream) Io.Cancelable!void {
    defer stream.close(io);

    // Too large for the stack of a concurrent task.
    const conn = gpa.create(varlink.Connection) catch return;
    defer gpa.destroy(conn);
    conn.init(stream, io);

    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    while (true) {
        _ = arena_state.reset(.retain_capacity);
        const call = conn.receiveCall(arena) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => {
                log.warn("closing connection, bad message: {t}", .{err});
                return;
            },
        } orelse return;
        log.info("call {s}", .{call.method});
        dispatch(conn, arena, call) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => {
                log.warn("closing connection, {s} failed: {t}", .{ call.method, err });
                return;
            },
        };
    }
}

fn dispatch(conn: *varlink.Connection, arena: Allocator, call: varlink.Call) varlink.Connection.SendError!void {
    var r: Responder = .{ .conn = conn, .oneway = call.oneway };

    if (std.mem.eql(u8, call.method, "org.varlink.service.GetInfo")) {
        var names: [interfaces.len][]const u8 = undefined;
        for (&names, interfaces) |*name, interface| name.* = interface.name;
        try r.reply(.{
            .vendor = "Example",
            .product = "Zig varlink demo",
            .version = "0.1.0",
            .url = "https://varlink.org",
            .interfaces = &names,
        }, .{});
    } else if (std.mem.eql(u8, call.method, "org.varlink.service.GetInterfaceDescription")) {
        const p = call.params(struct { interface: []const u8 }, arena) catch
            return r.invalidParameter("interface");
        for (interfaces) |interface| {
            if (std.mem.eql(u8, interface.name, p.interface)) {
                return r.reply(.{ .description = interface.description }, .{});
            }
        }
        try r.replyError("org.varlink.service.InterfaceNotFound", .{ .interface = p.interface });
    } else if (std.mem.eql(u8, call.method, "org.example.demo.Ping")) {
        const p = call.params(struct { ping: []const u8 }, arena) catch
            return r.invalidParameter("ping");
        try r.reply(.{ .pong = p.ping }, .{});
    } else if (std.mem.eql(u8, call.method, "org.example.demo.Count")) {
        const p = call.params(struct { upto: i64 }, arena) catch
            return r.invalidParameter("upto");
        if (!call.more) {
            return r.replyError("org.varlink.service.ExpectedMore", varlink.Empty{});
        }
        if (p.upto < 1) return r.invalidParameter("upto");
        if (p.upto > max_count) {
            return r.replyError("org.example.demo.LimitExceeded", .{ .max = max_count });
        }
        var value: i64 = 1;
        while (value <= p.upto) : (value += 1) {
            try r.reply(.{ .value = value }, .{ .continues = value < p.upto });
        }
    } else {
        const interface_len = std.mem.lastIndexOfScalar(u8, call.method, '.') orelse 0;
        const interface_name = call.method[0..interface_len];
        for (interfaces) |interface| {
            if (std.mem.eql(u8, interface.name, interface_name)) {
                return r.replyError("org.varlink.service.MethodNotFound", .{ .method = call.method });
            }
        }
        try r.replyError("org.varlink.service.InterfaceNotFound", .{ .interface = interface_name });
    }
}

/// Sends replies to one call, or drops them if the caller asked for none.
const Responder = struct {
    conn: *varlink.Connection,
    oneway: bool,

    fn reply(r: Responder, parameters: anytype, options: varlink.ReplyOptions) !void {
        if (r.oneway) return;
        try r.conn.reply(parameters, options);
    }

    fn replyError(r: Responder, name: []const u8, parameters: anytype) !void {
        if (r.oneway) return;
        try r.conn.replyError(name, parameters);
    }

    fn invalidParameter(r: Responder, parameter: []const u8) !void {
        try r.replyError("org.varlink.service.InvalidParameter", .{ .parameter = parameter });
    }
};
