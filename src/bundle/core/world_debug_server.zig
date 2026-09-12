const BundleContext = @import("../bundle.zig").BundleContext;
const Bundle = @import("../bundle.zig").Bundle;
const StageLabel = @import("../../scheduler/stage_label.zig").StageLabel;
const std = @import("std");

pub const WorldDebugServer = Bundle{
    .ContextConstructor = BundleContextConstructor,
    .SystemsConstructor = BundleSystems,
};

pub fn BundleContextConstructor(comptime _: type) BundleContext {
    return BundleContext.Builder.init()
        .addResource(*DebugServer)
        .build();
}

pub fn BundleSystems(comptime AppContext: type) type {
    const Resource = AppContext.Resource;
    const World = AppContext.World;
    return struct {
        fn listenToSocket(debug_server: *DebugServer, allocator: std.mem.Allocator, io: std.Io) !void {
            const address = try std.Io.net.IpAddress.parse("0.0.0.0", 8085);

            var listener = try address.listen(io, .{
                .reuse_address = true,
            });
            defer listener.deinit(io);

            std.log.debug("world debug server listening on http:///{f}", .{address.ip4});
            const quit: bool = false;

            while (!quit) {
                const stream = try listener.accept(io);

                // write request to DebugServer
                try debug_server.streams.append(allocator, stream);
            }
        }
        pub const startServerLabel: StageLabel = .Startup;
        pub fn startServer(
            allocator: std.mem.Allocator,
            io: std.Io,
            server_ptr: Resource(*DebugServer),
        ) !void {
            try server_ptr.startServer(allocator, io, listenToSocket);
        }
        pub const processServerRequestLabel: StageLabel = .Update;
        pub fn processServerRequest(allocator: std.mem.Allocator, io: std.Io, debug_server: Resource(*DebugServer), world: *const World) !void {
            debug_server.answerOneRequest(allocator, io, world, AppContext) catch |err| {
                std.log.err("Couldn't respond to request: {}", .{err});
                return err;
            };
        }
    };
}

pub const DebugServer = struct {
    server_thread: ?std.Thread = null,
    streams: std.ArrayList(std.Io.net.Stream) = .empty,
    mutex: std.Io.Mutex = .init,
    pub const init: @This() = .{};

    pub fn startServer(self: *@This(), allocator: std.mem.Allocator, io: std.Io, comptime listening_function: anytype) !void {
        const thread: std.Thread = std.Thread.spawn(.{}, listening_function, .{ self, allocator, io }) catch |err| {
            std.log.err("failed to spawn debug server: {}", .{err});
            return err;
        };
        self.server_thread = thread;
    }
    fn DebugRequestConstructor(comptime AppContext: type) type {
        return struct {
            /// "get", "len", "list_components"
            operation: []const u8,
            entt: ?AppContext.Entity = null,
            component: ?[]const u8 = null,
        };
    }
    pub fn answerOneRequest(self: *@This(), allocator: std.mem.Allocator, io: std.Io, world: anytype, comptime AppContext: type) !void {
        const DebugRequest = DebugRequestConstructor(AppContext);
        _ = world;
        if (self.streams.pop()) |stream| {
            defer stream.close(io);

            var read_buffer: [16 * 1024]u8 = undefined;
            var write_buffer: [16 * 1024]u8 = undefined;

            var reader = stream.reader(io, &read_buffer);
            var writer = stream.writer(io, &write_buffer);

            var http_server = std.http.Server.init(
                &reader.interface,
                &writer.interface,
            );

            var request: std.http.Server.Request = http_server.receiveHead() catch |err| {
                std.log.err("failed to receive request: {}", .{err});
                return;
            };

            std.log.debug("{s} {s}", .{
                @tagName(request.head.method),
                request.head.target,
            });

            // with body
            if (request.head.content_length) |content_length| {
                var body_buffer: [16 * 1024]u8 = undefined;
                var body_reader: *std.Io.Reader = request.readerExpectNone(&body_buffer);

                const body = try body_reader.readAlloc(allocator, content_length);
                defer allocator.free(body);

                std.log.debug("{s}\n", .{body});

                const debug_request_parsed = std.json.parseFromSlice(DebugRequest, allocator, body, .{}) catch |err| {
                    switch (err) {
                        error.MissingField => try request.respond("Missing field", .{
                            .status = .bad_request,
                            .extra_headers = &.{
                                .{ .name = "content-type", .value = "text/plain" },
                            },
                        }),
                        else => {},
                    }
                    return err;
                };
                defer debug_request_parsed.deinit();

                const debug_request = debug_request_parsed.value;
                if (std.mem.eql(u8, debug_request.operation, "len")) {
                    // if(debug_request.component) |component_name| {
                    //     if(AppContext.Components.getIdFromName(component_name)) |component_tid| {
                    //         switch (component_tid) {
                    //             inline else => |component| {
                    //                 world.len(
                    //             }
                    //         }
                    //     }
                    // }
                }

                try request.respond("Hello from zig 0.16 with body\n", .{
                    .status = .ok,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "text/plain" },
                    },
                });
            } else {
                try request.respond("Hello from zig 0.16 without body\n", .{
                    .status = .ok,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "text/plain" },
                    },
                });
            }
        }
    }
};
