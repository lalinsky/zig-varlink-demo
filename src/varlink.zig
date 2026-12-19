//! Minimal varlink protocol support, shared by the server and the client.
//!
//! A varlink message is a single JSON object followed by a NUL byte. This file
//! only deals with that framing and with the three message shapes (call, reply,
//! error); what the methods mean is up to the caller.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Largest message we are willing to receive or buffer for sending.
pub const max_message_size = 64 * 1024;

/// Use as `parameters` when a call or reply has none. (A bare `.{}` is a tuple
/// and would be serialized as `[]` instead of `{}`.)
pub const Empty = struct {};

/// A method call, as received by a server.
pub const Call = struct {
    method: []const u8,
    parameters: ?std.json.Value = null,
    oneway: bool = false,
    more: bool = false,
    upgrade: bool = false,

    /// Decodes the call parameters into `T`.
    pub fn params(call: Call, comptime T: type, arena: Allocator) !T {
        const value = call.parameters orelse std.json.Value{ .object = .empty };
        return std.json.parseFromValueLeaky(T, arena, value, .{});
    }
};

pub const ReplyOptions = struct {
    /// More replies to the same call will follow.
    continues: bool = false,
};

pub const CallFlags = struct {
    oneway: bool = false,
    more: bool = false,
};

/// A reply, as received by a client, before the parameters are decoded.
const RawReply = struct {
    parameters: ?std.json.Value = null,
    @"error": ?[]const u8 = null,
    continues: bool = false,
};

pub fn Reply(comptime T: type) type {
    return struct {
        parameters: T,
        /// More replies to the same call will follow.
        continues: bool,
    };
}

/// One end of a varlink connection. Must not be moved after `init`, because the
/// reader and writer point into the buffers stored here.
pub const Connection = struct {
    reader: Io.net.Stream.Reader,
    writer: Io.net.Stream.Writer,
    read_buffer: [max_message_size]u8,
    write_buffer: [max_message_size]u8,
    /// Name of the error returned by the last failed call, valid until the
    /// arena passed to `receiveReply` is freed.
    last_error: ?[]const u8,

    pub fn init(conn: *Connection, stream: Io.net.Stream, io: Io) void {
        conn.reader = stream.reader(io, &conn.read_buffer);
        conn.writer = stream.writer(io, &conn.write_buffer);
        conn.last_error = null;
    }

    // -- raw messages ------------------------------------------------------

    pub const SendError = Io.net.Stream.Writer.Error;

    /// Serializes `message` as JSON and sends it, NUL terminated.
    pub fn send(conn: *Connection, message: anytype) SendError!void {
        conn.write(message) catch |err| switch (err) {
            error.WriteFailed => return conn.writer.err.?,
        };
    }

    fn write(conn: *Connection, message: anytype) Io.Writer.Error!void {
        const w = &conn.writer.interface;
        try std.json.Stringify.value(message, .{ .emit_null_optional_fields = false }, w);
        try w.writeByte(0);
        try w.flush();
    }

    /// Receives one message and decodes it into `T`. Returns null if the peer
    /// closed the connection.
    pub fn receive(conn: *Connection, comptime T: type, arena: Allocator) !?T {
        const bytes = conn.reader.interface.takeSentinel(0) catch |err| switch (err) {
            error.EndOfStream => return null,
            error.StreamTooLong => return error.MessageTooLarge,
            error.ReadFailed => return conn.reader.err.?,
        };
        return try std.json.parseFromSliceLeaky(T, arena, bytes, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
        });
    }

    // -- server side -------------------------------------------------------

    pub fn receiveCall(conn: *Connection, arena: Allocator) !?Call {
        return conn.receive(Call, arena);
    }

    pub fn reply(conn: *Connection, parameters: anytype, options: ReplyOptions) !void {
        try conn.send(.{
            .parameters = parameters,
            .continues = if (options.continues) true else @as(?bool, null),
        });
    }

    pub fn replyError(conn: *Connection, name: []const u8, parameters: anytype) !void {
        try conn.send(.{ .@"error" = name, .parameters = parameters });
    }

    // -- client side -------------------------------------------------------

    pub fn sendCall(conn: *Connection, method: []const u8, parameters: anytype, flags: CallFlags) !void {
        try conn.send(.{
            .method = method,
            .parameters = parameters,
            .oneway = if (flags.oneway) true else @as(?bool, null),
            .more = if (flags.more) true else @as(?bool, null),
        });
    }

    /// Receives one reply. If the service replied with an error, returns
    /// `error.VarlinkError` and stores the error name in `last_error`.
    pub fn receiveReply(conn: *Connection, comptime T: type, arena: Allocator) !Reply(T) {
        const raw = try conn.receive(RawReply, arena) orelse return error.ConnectionClosed;
        if (raw.@"error") |name| {
            conn.last_error = name;
            return error.VarlinkError;
        }
        const value = raw.parameters orelse std.json.Value{ .object = .empty };
        return .{
            .parameters = try std.json.parseFromValueLeaky(T, arena, value, .{ .ignore_unknown_fields = true }),
            .continues = raw.continues,
        };
    }

    /// Calls a method and waits for its single reply.
    pub fn call(conn: *Connection, arena: Allocator, method: []const u8, parameters: anytype, comptime Result: type) !Result {
        try conn.sendCall(method, parameters, .{});
        return (try conn.receiveReply(Result, arena)).parameters;
    }
};
