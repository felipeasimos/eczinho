const std = @import("std");
const rl = @import("raylib");
const options = @import("options");
const ecs = @import("eczinho");
pub const tracy_impl = @import("tracy_impl");
const tracy = @import("tracy");
const physics2d = ecs.CoreBundles.physics2d;
const world_debug_server = ecs.CoreBundles.world_debug_server;

pub const tracy_options: tracy.Options = .{
    .on_demand = true,
    .no_broadcast = false,
    .only_localhost = true,
    .only_ipv4 = false,
    .delayed_init = false,
    .manual_lifetime = false,
    .verbose = false,
    .data_port = null,
    .broadcast_port = null,
    .default_callstack_depth = 0,
};

const SCREEN_WIDTH = 800;
const SCREEN_HEIGHT = 400;

// components
const Position = ecs.CoreBundles.transform2d.Position;
const Velocity = ecs.CoreBundles.physics2d.Velocity;
const Visible = ecs.CoreBundles.visibility.Visible;
const AngularVelocity = struct {};
const Score = struct { player: u32 = 0, enemy: u32 = 0 };
const Static = ecs.CoreBundles.physics2d.Static;
const Dynamic = ecs.CoreBundles.physics2d.Dynamic;
const Physics2DBody = ecs.CoreBundles.physics2d.Physical2DBody;
const SquareCollider = ecs.CoreBundles.physics2d.SquareCollider;
const Material = ecs.CoreBundles.physics2d.Material;
const Mass = ecs.CoreBundles.physics2d.Mass;

// events
const GoalCollision = enum { Left, Right };

const Context = ecs.AppContextBuilder.init()
    .setDenseStorageConfig(.{ .Tables = .{} })
    .addEvent(GoalCollision)
    .addResource(std.Random)
    .addResource(Score)
    .addBundle(ecs.CoreBundles.Transform)
    .addBundle(ecs.CoreBundles.Visibility)
    .addBundle(ecs.CoreBundles.Physics2D)
    .addBundle(ecs.CoreBundles.WorldDebugServer)
    .build();

const World = Context.World;
const Commands = Context.Commands;
const EventReader = Context.EventReader;
const EventWriter = Context.EventWriter;
const Query = Context.Query;
const Resource = Context.Resource;
const Entity = Context.Entity;
const Removed = Context.Removed;
const Delta = Context.Delta;

fn handleExit(
    writer: EventWriter(ecs.AppEvents.AppExit),
) void {
    if (rl.windowShouldClose()) {
        writer.write(ecs.AppEvents.AppExit{});
    }
}
fn spawnSquareOnClick(commands: Commands) !void {
    if (!rl.isMouseButtonReleased(.right)) return;
    const mouse_vec = rl.getMousePosition();
    _ = commands.spawn()
        .add(Velocity{ .x = 0, .y = 0, .radians = 0 })
        .add(Position{ .x = mouse_vec.x, .y = mouse_vec.y })
        .add(Visible.Visible)
        .add(Dynamic{})
        .add(Mass{ .inverse_inertia = 0.1, .inverse_mass = 0.1 })
        .add(Physics2DBody{})
        .add(Material{ .density = 0.1, .friction = 0.1, .restitution = 1 })
        .add(SquareCollider{ .half_size = 10 });
}

fn spawnSquare(commands: Commands) !void {
    const width: f32 = @floatFromInt(rl.getScreenWidth());
    const height: f32 = @floatFromInt(rl.getScreenHeight());

    _ = commands.spawn()
        .add(Velocity{ .x = 0, .y = 0, .radians = 0 })
        .add(Position{ .x = width / 2, .y = height / 2 })
        .add(Visible.Visible)
        .add(Dynamic{})
        .add(Mass{ .inverse_inertia = 0.1, .inverse_mass = 0.1 })
        .add(Physics2DBody{})
        .add(Material{ .density = 0.1, .friction = 0.1, .restitution = 1 })
        .add(SquareCollider{ .half_size = 10 });
}
fn spawnGround(commands: Commands) !void {
    const width: f32 = @floatFromInt(rl.getScreenWidth());
    const height: f32 = @floatFromInt(rl.getScreenHeight());

    // for (0..10) |i| {
    const x = width / 4 + (11 * @as(f32, @floatFromInt(0)));
    _ = commands.spawn()
        .add(Position{ .x = x, .y = height - 30 })
        .add(Visible.Visible)
        .add(Material{ .density = 0.1, .friction = 0.1, .restitution = 0.5 })
        .add(Mass{ .inverse_inertia = 0.1, .inverse_mass = 0 })
        .add(Velocity{ .x = 0, .y = 0, .radians = 0 })
        .add(Static{})
        .add(Physics2DBody{})
        .add(SquareCollider{ .half_size = 10 });
    // }
}

fn startRender() void {
    rl.beginDrawing();
    rl.clearBackground(rl.Color.black);
}

fn endRender() void {
    rl.endDrawing();
}

fn renderObjects(q: Query(.{ .q = &.{ Position, physics2d.SquareCollider, Visible } })) void {
    var iter = q.iter();
    while (iter.next()) |data| {
        const pos, const square, const vis = data;
        if (vis == .Hidden) continue;
        rl.drawRectangleLinesEx(
            .{ .x = pos.x, .y = pos.y, .width = square.half_size * 2, .height = square.half_size * 2 },
            2,
            rl.Color.white,
        );
    }
}

fn renderEntityIds(q: Query(.{ .q = &.{ Position, Visible, Entity } }), world: *const World) !void {
    var iter = q.iter();
    while (iter.next()) |data| {
        const pos, const vis, const entt: Entity = data;
        if (vis == .Hidden) continue;
        const font_size: usize = 15;
        var buf: [1024]u8 = undefined;
        const location = world.entity_registry.getEntityLocationConst(entt);
        const str = try std.fmt.bufPrintZ(&buf, "query entt: {}|location entt: {}|location dense index: {}|location storage: {x}|location len: {}", .{ entt.toInt(), location.storage.getConst(Entity, location.dense_index).toInt(), location.dense_index, @intFromPtr(location.storage), location.storage.len() });
        rl.drawText(
            str,
            @as(i32, @intFromFloat(pos.x)),
            @as(i32, @intFromFloat(pos.y)),
            font_size,
            rl.Color.red,
        );
    }
}

fn renderFPS(delta: Delta) !void {
    const font_size: usize = 30;
    var buf: [1024]u8 = undefined;
    const str = try std.fmt.bufPrintZ(&buf, "FPS (rl): {}, FPS (delta): {}", .{ rl.getFPS(), 1.0 / delta.delta(f32) });
    const screen_width: i32 = rl.getScreenWidth();
    const text_width = rl.measureText(str, font_size);
    rl.drawText(str, @divFloor(screen_width, 2) - @divFloor(text_width, 2), 0, font_size, rl.Color.white);
}

fn renderScore(score: Resource(Score)) !void {
    const enemy_score = score.enemy;
    const player_score = score.player;
    const font_size: usize = 100;
    var buf: [1024]u8 = undefined;
    const str = try std.fmt.bufPrintZ(&buf, "{} | {}", .{ enemy_score, player_score });
    const screen_width: i32 = rl.getScreenWidth();
    const screen_height: i32 = rl.getScreenHeight();
    const text_width = rl.measureText(str, font_size);
    rl.drawText(
        str,
        @divFloor(screen_width, 2) - @divFloor(text_width, 2),
        @divFloor(screen_height, 2),
        font_size,
        rl.Color.white,
    );
}

const ConstraintBuilder = Context.ConstraintBuilder;

pub fn main(init: std.process.Init) !void {
    // var debug_allocator = std.heap.DebugAllocator(.{ .safety = true }).init;
    // defer _ = debug_allocator.deinit();
    // const allocator = debug_allocator.allocator();

    const allocator = std.heap.smp_allocator;

    // var uring: std.Io.Uring = undefined;
    // try std.Io.Uring.init(&uring, allocator, .{});
    // const io = uring.io();
    const io = init.io;

    rl.setConfigFlags(.{
        .fullscreen_mode = false,
    });
    rl.initWindow(SCREEN_WIDTH, SCREEN_HEIGHT, std.fmt.comptimePrint("Pong with eczinho - {s}", .{options.git_commit_hash}));
    defer rl.closeWindow();
    // let's control FPS manually
    rl.setTargetFPS(0);

    var app = try ecs.AppBuilder.init(Context)
        .addSystem(.Startup, spawnGround)
        .addSystem(.Startup, spawnSquare)
        .addSystem(.Update, handleExit)
        .addSystem(.Update, spawnSquareOnClick)
        .addSystem(.Render, startRender)
        .addSystem(.Render, renderFPS)
        .addSystem(.Render, renderObjects)
        .addSystem(.Render, renderEntityIds)
        .addSystem(.Render, endRender)
        .addConstraint(ConstraintBuilder.stageNumThreads(.Render, 1))
        .addConstraint(ConstraintBuilder.globalEventSimulationLifetime())
        .addConstraint(ConstraintBuilder.globalFixedStepInterval(std.Io.Duration.fromNanoseconds(16_666_666))) // 60 FPS
        .build(allocator, io);
    defer app.deinit();
    var prng = std.Random.DefaultPrng.init(blk: {
        // SAFETY: defined immediatly after
        var seed: u64 = undefined;
        io.random(std.mem.asBytes(&seed));
        break :blk seed;
    });
    var engine = ecs.CoreBundles.physics2d.Physics2DEngine.init(50);
    var debug_server: world_debug_server.DebugServer = .init;
    app.insertResource(&debug_server);
    app.insertResource(&engine);
    app.insertResource(prng.random());
    app.insertResource(Score{});

    try app.run();
}
