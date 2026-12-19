const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const varlink = b.createModule(.{
        .root_source_file = b.path("src/varlink.zig"),
        .target = target,
        .optimize = optimize,
    });

    for ([_][]const u8{ "server", "client" }) |name| {
        const exe = b.addExecutable(.{
            .name = b.fmt("varlink-demo-{s}", .{name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("src/{s}.zig", .{name})),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "varlink", .module = varlink }},
            }),
        });
        b.installArtifact(exe);

        const run = b.addRunArtifact(exe);
        run.addPassthruArgs();
        b.step(b.fmt("run-{s}", .{name}), b.fmt("Run the {s}", .{name})).dependOn(&run.step);
    }
}
