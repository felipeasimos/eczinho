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
            debug_server.answerOneRequest(AppContext, allocator, io, world) catch |err| {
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
    fn parseRequestBody(comptime AppContext: type, allocator: std.mem.Allocator, request: *std.http.Server.Request) !DebugRequestConstructor(AppContext) {
        const DebugRequest = DebugRequestConstructor(AppContext);

        return DebugRequest.init(allocator, request) catch |err| {
            switch (err) {
                error.MissingField => try request.respond("{{\"errors\": [\"Missing Field\"] }}", .{
                    .status = .bad_request,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "application/json" },
                    },
                }),
                else => {},
            }
            return err;
        };
    }
    fn processEntitiesRequest(comptime AppContext: type, allocator: std.mem.Allocator, world: *const AppContext.World, _: DebugRequestConstructor(AppContext), http_request: *std.http.Server.Request) !void {
        const DebugResponseEntities = DebugResponseEntitiesConstructor(AppContext);
        var json_response_buffer: [16 * 1024]u8 = undefined;
        var response_writer = std.Io.Writer.fixed(&json_response_buffer);

        var value = try DebugResponseEntities.init(allocator, world);
        defer value.deinit(allocator);
        const formatter = std.json.fmt(value, .{ .whitespace = .indent_2 });
        try formatter.format(&response_writer);

        try http_request.respond(json_response_buffer[0..response_writer.end], .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
            },
        });
    }

    fn processLenRequest(comptime AppContext: type, world: *const AppContext.World, _: DebugRequestConstructor(AppContext), http_request: *std.http.Server.Request) !void {
        const DebugResponseLen = DebugResponseLenConstructor(AppContext);
        var json_response_buffer: [16 * 1024]u8 = undefined;
        var response_writer = std.Io.Writer.fixed(&json_response_buffer);

        const value = DebugResponseLen.init(world);
        const formatter = std.json.fmt(value, .{ .whitespace = .indent_2 });
        try formatter.format(&response_writer);

        try http_request.respond(json_response_buffer[0..response_writer.end], .{
            .status = .ok,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
            },
        });
    }
    fn processHasRequest(comptime AppContext: type, world: *const AppContext.World, debug_request: DebugRequestConstructor(AppContext), http_request: *std.http.Server.Request) !void {
        const DebugResponseHas = DebugResponseHasConstructor(AppContext);
        var json_response_buffer: [16 * 1024]u8 = undefined;
        var response_writer = std.Io.Writer.fixed(&json_response_buffer);

        var err_response: [:0]const u8 = "{{\"errors\": [\"Missing valid component and entity\"] }}";
        if (debug_request.component()) |component_tid| {
            err_response = "{{\"errors\": [\"Missing valid entity\"] }}";
            if (debug_request.entity()) |entt| {
                const value = DebugResponseHas.init(world, entt, component_tid);
                const formatter = std.json.fmt(value, .{ .whitespace = .indent_2 });
                try formatter.format(&response_writer);
                try http_request.respond(json_response_buffer[0..response_writer.end], .{
                    .status = .ok,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "application/json" },
                    },
                });
            }
        }
        if (debug_request.entity() != null) {
            err_response = "{{\"errors\": [\"Missing valid component\"] }}";
        }
        try http_request.respond(err_response, .{
            .status = .bad_request,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
            },
        });
    }
    fn processGetRequest(comptime AppContext: type, world: *const AppContext.World, debug_request: DebugRequestConstructor(AppContext), http_request: *std.http.Server.Request) !void {
        const DebugResponseGet = DebugResponseGetConstructor(AppContext);
        var json_response_buffer: [16 * 1024]u8 = undefined;
        var response_writer = std.Io.Writer.fixed(&json_response_buffer);

        var err_response: [:0]const u8 = "{{\"errors\": [\"Missing valid component and entity\"] }}";
        if (debug_request.component()) |component_tid| {
            err_response = "{{\"errors\": [\"Missing valid entity\"] }}";
            if (debug_request.entity()) |entt| {
                const value = DebugResponseGet.init(world, entt, component_tid);
                const formatter = std.json.fmt(value, .{ .whitespace = .indent_2 });
                try formatter.format(&response_writer);
                try http_request.respond(json_response_buffer[0..response_writer.end], .{
                    .status = .ok,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "application/json" },
                    },
                });
            }
        }
        if (debug_request.entity() != null) {
            err_response = "{{\"errors\": [\"Missing valid component\"] }}";
        }
        try http_request.respond(err_response, .{
            .status = .bad_request,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
            },
        });
    }
    fn processEntityInfoRequest(comptime AppContext: type, allocator: std.mem.Allocator, world: *const AppContext.World, debug_request: DebugRequestConstructor(AppContext), http_request: *std.http.Server.Request) !void {
        const DebugResponseEntityInfo = DebugResponseEntityInfoConstructor(AppContext);
        var json_response_buffer: [16 * 1024]u8 = undefined;
        var response_writer = std.Io.Writer.fixed(&json_response_buffer);

        if (debug_request.entity()) |entt| {
            var value = try DebugResponseEntityInfo.init(allocator, world, entt);
            defer value.deinit(allocator);
            const formatter = std.json.fmt(value, .{ .whitespace = .indent_2 });
            try formatter.format(&response_writer);
            try http_request.respond(json_response_buffer[0..response_writer.end], .{
                .status = .ok,
                .extra_headers = &.{
                    .{ .name = "content-type", .value = "application/json" },
                },
            });
        }

        try http_request.respond("{{\"errors\": [\"Missing valid entity\"] }}", .{
            .status = .bad_request,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
            },
        });
    }
    fn processRequest(comptime AppContext: type, allocator: std.mem.Allocator, world: *const AppContext.World, debug_request: DebugRequestConstructor(AppContext), http_request: *std.http.Server.Request) !void {
        // LEN
        if (std.mem.eql(u8, debug_request.operation(), "len")) {
            return processLenRequest(AppContext, world, debug_request, http_request);
        }
        // HAS
        if (std.mem.eql(u8, debug_request.operation(), "has")) {
            return processHasRequest(AppContext, world, debug_request, http_request);
        }
        // GET
        if (std.mem.eql(u8, debug_request.operation(), "get")) {
            return processGetRequest(AppContext, world, debug_request, http_request);
        }
        // ENTITY INFO
        if (std.mem.eql(u8, debug_request.operation(), "entity_info")) {
            return processEntityInfoRequest(AppContext, allocator, world, debug_request, http_request);
        }
        // ENTITIES
        if (std.mem.eql(u8, debug_request.operation(), "entities")) {
            return processEntitiesRequest(AppContext, allocator, world, debug_request, http_request);
        }
        try http_request.respond("{{\"errors\": [\"Invalid Operation\"] }}", .{
            .status = .bad_request,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json" },
            },
        });
    }
    fn DebugResponseLenConstructor(comptime AppContext: type) type {
        return struct {
            count: usize,
            pub fn init(world: *const AppContext.World) @This() {
                return .{
                    .count = world.len(),
                };
            }
        };
    }
    fn DebugResponseHasConstructor(comptime AppContext: type) type {
        return struct {
            has: bool,
            pub fn init(world: *const AppContext.World, entt: AppContext.Entity, component: AppContext.Components.ComponentTypeId) @This() {
                return .{
                    .has = switch (component) {
                        inline else => |comptime_tid| blk: {
                            const Component = AppContext.Components.getType(comptime_tid);
                            break :blk world.has(Component, entt);
                        },
                    },
                };
            }
        };
    }
    fn DebugResponseGetConstructor(comptime AppContext: type) type {
        return struct {
            value: ?AppContext.Components.Union,
            pub fn init(world: *const AppContext.World, entt: AppContext.Entity, component: AppContext.Components.ComponentTypeId) @This() {
                return .{
                    .value = switch (component) {
                        inline else => |comptime_tid| blk: {
                            const Component = AppContext.Components.getType(comptime_tid);
                            if (!world.has(Component, entt)) {
                                break :blk null;
                            }
                            if (@sizeOf(Component) == 0) {
                                break :blk AppContext.Components.getAsUnion(Component{});
                            } else {
                                break :blk AppContext.Components.getAsUnion(world.getConst(Component, entt));
                            }
                        },
                    },
                };
            }
        };
    }
    fn DebugResponseEntityInfoConstructor(comptime AppContext: type) type {
        return struct {
            components: std.ArrayList(AppContext.Components.Union),
            pub fn init(allocator: std.mem.Allocator, world: *const AppContext.World, entt: AppContext.Entity) !@This() {
                var components: std.ArrayList(AppContext.Components.Union) = .empty;
                comptime var iter = AppContext.Components.TypeIterator.init();
                inline while (iter.nextType()) |Component| {
                    if (world.has(Component, entt)) {
                        const value = blk: {
                            if (@sizeOf(Component) == 0) {
                                break :blk AppContext.Components.getAsUnion(Component{});
                            } else {
                                break :blk AppContext.Components.getAsUnion(world.getConst(Component, entt));
                            }
                        };
                        try components.append(allocator, value);
                    }
                }
                return .{ .components = components };
            }
            pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
                self.components.deinit(allocator);
            }
        };
    }
    fn DebugResponseEntitiesConstructor(comptime AppContext: type) type {
        return struct {
            entities: std.ArrayList(AppContext.Entity.Int),
            pub fn init(allocator: std.mem.Allocator, world: *const AppContext.World) !@This() {
                var entities: std.ArrayList(AppContext.Entity.Int) = .empty;
                var arch_iter = world.archetype_store.iterator();
                while (arch_iter.next()) |arch| {
                    try entities.appendSlice(allocator, @ptrCast(arch.*.entities.items));
                }
                return .{ .entities = entities };
            }
            pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
                self.entities.deinit(allocator);
            }
        };
    }

    // const DebugResponseGetConstructor = struct {
    // }
    fn DebugRequestConstructor(comptime AppContext: type) type {
        return struct {
            const Json = struct {
                /// "get", "len", "list_components"
                operation: []const u8,
                entity: ?AppContext.Entity.Int = null,
                component: ?[]const u8 = null,
            };
            parsed: std.json.Parsed(Json),
            /// json may contain pointers to this
            body_buffer: []u8,
            /// parse json, allocating buffer for body
            pub fn init(allocator: std.mem.Allocator, request: *std.http.Server.Request) !@This() {
                if (request.head.content_length) |content_length| {
                    var reader_buffer: [16 * 1024]u8 = undefined;
                    var body_reader: *std.Io.Reader = request.readerExpectNone(&reader_buffer);

                    const body = try body_reader.readAlloc(allocator, content_length);

                    std.log.debug("{s}\n", .{body});

                    const new_json = try std.json.parseFromSlice(Json, allocator, body, .{});
                    return .{
                        .parsed = new_json,
                        .body_buffer = body,
                    };
                }
                return error.MissingBody;
            }
            pub fn operation(self: @This()) []const u8 {
                return self.parsed.value.operation;
            }
            pub fn component(self: @This()) ?AppContext.Components.ComponentTypeId {
                if (self.parsed.value.component) |component_name| {
                    return AppContext.Components.getIdFromLastName(component_name);
                }
                if (self.parsed.value.component) |component_name| {
                    return AppContext.Components.getIdFromName(component_name);
                }
                return null;
            }
            pub fn entity(self: @This()) ?AppContext.Entity {
                if (self.parsed.value.entity) |entt| {
                    return .fromInt(entt);
                }
                return null;
            }
            pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
                allocator.free(self.body_buffer);
                self.parsed.deinit();
            }
        };
    }
    pub fn answerOneRequest(self: *@This(), comptime AppContext: type, allocator: std.mem.Allocator, io: std.Io, world: *const AppContext.World) !void {
        const DebugRequest = DebugRequestConstructor(AppContext);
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
            if (request.head.content_length) |_| {
                var debug_request: DebugRequest = try parseRequestBody(AppContext, allocator, &request);
                defer debug_request.deinit(allocator);

                try processRequest(AppContext, allocator, world, debug_request, &request);

                try request.respond("Hello from zig 0.16 with body\n", .{
                    .status = .ok,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "text/plain" },
                    },
                });
            } else {
                try request.respond("{{\"errors\": [\"No Body\"] }}", .{
                    .status = .bad_request,
                    .extra_headers = &.{
                        .{ .name = "content-type", .value = "application/json" },
                    },
                });
            }
        }
    }
};
