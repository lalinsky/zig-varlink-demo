const std = @import("std");
const Io = std.Io;
const varlink = @import("varlink");

const default_socket_path = "/tmp/org.example.demo.sock";

const print = std.debug.print;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const path = if (args.len > 1) args[1] else default_socket_path;

    const address = try Io.net.UnixAddress.init(path);
    const stream = try address.connect(io);
    defer stream.close(io);

    const conn = try arena.create(varlink.Connection);
    conn.init(stream, io);

    // Every varlink service describes itself.
    const info = try conn.call(arena, "org.varlink.service.GetInfo", varlink.Empty{}, struct {
        vendor: []const u8,
        product: []const u8,
        version: []const u8,
        url: []const u8,
        interfaces: []const []const u8,
    });
    print("connected to {s} {s} by {s}\n", .{ info.product, info.version, info.vendor });
    for (info.interfaces) |interface| print("  implements {s}\n", .{interface});

    // A plain call with a single reply.
    const pong = try conn.call(arena, "org.example.demo.Ping", .{ .ping = "hello from zig" }, struct {
        pong: []const u8,
    });
    print("Ping -> {s}\n", .{pong.pong});

    // A call with "more": the service keeps replying until `continues` is false.
    try conn.sendCall("org.example.demo.Count", .{ .upto = 5 }, .{ .more = true });
    while (true) {
        const reply = try conn.receiveReply(struct { value: i64 }, arena);
        print("Count -> {d}\n", .{reply.parameters.value});
        if (!reply.continues) break;
    }

    // A call that the service rejects with an error.
    try conn.sendCall("org.example.demo.Count", .{ .upto = 1000 }, .{ .more = true });
    if (conn.receiveReply(struct { value: i64 }, arena)) |_| {
        print("Count(1000) unexpectedly succeeded\n", .{});
    } else |err| switch (err) {
        error.VarlinkError => print("Count(1000) -> error {s}\n", .{conn.last_error.?}),
        else => |e| return e,
    }
}
