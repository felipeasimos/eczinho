const std = @import("std");
const rl = @import("raylib");
const options = @import("options");
const ecs = @import("eczinho");
pub const tracy_impl = @import("tracy_impl");
const tracy = @import("tracy");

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
const PADDLE_WIDTH = 50;
const PADDLE_HEIGHT = 200;
const BALL_SIDE = 10;
// const BALL_MAX_SPEED = 300;
// const BALL_MIN_SPEED = 200;
// const PADDLE_SPEED = 120;
const BALL_MAX_SPEED = 0.12;
const BALL_MIN_SPEED = 0.08;
const PADDLE_SPEED = 0.04;

// components
const Position = ecs.CoreBundles.transform.Position;
const Visible = ecs.CoreBundles.visibility.Visible;
const Velocity = struct {
    x: f32,
    y: f32,
};
const Rect = struct {
    width: f32,
    height: f32,
};
const Player = struct {};
const Paddle = struct {};
const Enemy = struct {};
const Ball = struct {};
const Score = struct { player: u32 = 0, enemy: u32 = 0 };

// events
const GoalCollision = enum { Left, Right };

const Context = ecs.AppContextBuilder.init()
    .addEvent(GoalCollision)
    .addResource(std.Random)
    .addResource(Score)
    .addBundle(ecs.CoreBundles.Transform)
    .addBundle(ecs.CoreBundles.Visibility)
    .addComponents(&.{
        Velocity,
        Rect,
        Player,
        Enemy,
        Paddle,
    })
    .addComponentWithConfig(Ball, .{
        .storage_type = .Sparse,
        .track_metadata = .{
            .removed = true,
            .added = true,
        },
    })
    .build();

const Commands = Context.Commands;
const EventReader = Context.EventReader;
const EventWriter = Context.EventWriter;
const Query = Context.Query;
const Resource = Context.Resource;
const Entity = Context.Entity;
const Removed = Context.Removed;
const Delta = Context.Delta;

// fn updatePositions(q: Query(.{ .q = &.{ *Position, Velocity } }), delta: Delta) void {
fn updatePositions(q: Query(.{ .q = &.{ *Position, Velocity } })) void {
    var iter = q.iter();
    // const dt: f32 = delta.delta(f32);
    while (iter.next()) |tuple| {
        const pos_ptr, const vel = tuple;
        // pos_ptr.get().x += vel.x * dt;
        // pos_ptr.get().y += vel.y * dt;
        pos_ptr.get().x += vel.x;
        pos_ptr.get().y += vel.y;
    }
}

fn reactGoalCollision(
    commands: Commands,
    res: Resource(*Score),
    q: Query(.{ .q = &.{Entity}, .with = &.{Ball} }),
    reader: EventReader(GoalCollision),
) !void {
    const single = q.optSingle() orelse return;
    if (reader.readOne()) |goal| {
        reader.clear();
        const entt = single[0];
        commands.remove(Ball, entt);
        switch (goal) {
            .Right => res.enemy += 1,
            .Left => res.player += 1,
        }
    }
}

fn checkCollision(
    a: anytype,
    b: anytype,
    // a: struct { Rect, Position },
    // b: struct { Rect, Position },
) bool {
    const a_rect, const a_pos = a;
    const b_rect, const b_pos = b;

    const a_min_x = a_pos.x;
    const a_min_y = a_pos.y;
    const a_max_x = a_pos.x + a_rect.width;
    const a_max_y = a_pos.y + a_rect.height;

    const b_min_x = b_pos.x;
    const b_min_y = b_pos.y;
    const b_max_x = b_pos.x + b_rect.width;
    const b_max_y = b_pos.y + b_rect.height;

    return a_min_x < b_max_x and
        a_max_x > b_min_x and
        a_min_y < b_max_y and
        a_max_y > b_min_y;
}

const ball = Query(.{ .q = &.{ Rect, Position }, .with = &.{Ball} });
fn checkGoalCollision(b: ball, writer: EventWriter(GoalCollision)) void {
    if (b.peek()) |single| {
        const rect, const pos = single;
        if (pos.x + rect.width > @as(f32, @floatFromInt(rl.getScreenWidth()))) {
            writer.write(GoalCollision.Right);
        } else if (pos.x < 0) {
            writer.write(GoalCollision.Left);
        }
    }
}

const ball_ptr = Query(.{ .q = &.{ Rect, *Position, *Velocity }, .with = &.{Ball} });
const enemy = Query(.{ .q = &.{ Rect, Position }, .with = &.{Enemy} });
const player = Query(.{ .q = &.{ Rect, Position }, .with = &.{Player} });
fn checkPaddleBallCollision(b: ball_ptr, e: enemy, p: player) !void {
    const ball_rect, const ball_pos_ptr, const ball_vel_ptr = b.optSingle() orelse return;
    const enemy_info = e.single();
    const player_info = p.single();
    const result: ?struct { f32, f32 } = collision_result: {
        if (checkCollision(.{ ball_rect, ball_pos_ptr.clone() }, enemy_info)) {
            const enemy_half = enemy_info[1].y + (enemy_info[0].height / 2);
            const ball_half = ball_pos_ptr.clone().y + (ball_rect.height / 2);
            const safe_x = @as(f32, @floatFromInt(rl.getScreenWidth())) - enemy_info[0].width - ball_rect.width;
            const center_diff = (ball_half - enemy_half) / enemy_half;
            break :collision_result .{ safe_x, center_diff };
        } else if (checkCollision(.{ ball_rect, ball_pos_ptr.clone() }, player_info)) {
            const player_half = player_info[1].y + (player_info[0].height / 2);
            const ball_half = ball_pos_ptr.clone().y + (ball_rect.height / 2);

            const safe_x = player_info[0].width;
            const center_diff = (ball_half - player_half) / player_half;
            break :collision_result .{ safe_x, center_diff };
        }
        break :collision_result null;
    };
    if (result) |collision_info| {
        const safe_x, const center_diff = collision_info;
        ball_vel_ptr.get().x *= -1.2;
        ball_pos_ptr.get().x = safe_x;

        ball_vel_ptr.get().y = center_diff * BALL_MAX_SPEED;
    }
}

fn checkTopBottomCollision(q: Query(.{ .q = &.{ Rect, *Position, *Velocity }, .with = &.{Ball} })) void {
    const rect, const pos_ptr, const vel_ptr = q.optSingle() orelse return;

    if (pos_ptr.clone().y + rect.height > @as(f32, @floatFromInt(rl.getScreenHeight())) and vel_ptr.clone().y > 0) {
        vel_ptr.get().y *= -1;
        pos_ptr.get().y = @as(f32, @floatFromInt(rl.getScreenHeight())) - rect.height - 1;
    } else if (pos_ptr.clone().y < 0 and vel_ptr.clone().y < 0) {
        vel_ptr.get().y *= -1;
        pos_ptr.get().y = 1;
    }
}

fn handleInputs(
    q: Query(.{ .q = &.{ *Velocity, Position, Rect }, .with = &.{Player} }),
    writer: EventWriter(ecs.AppEvents.AppExit),
) void {
    const vel_ptr, const pos, const rect = q.single();
    if (rl.isKeyDown(rl.KeyboardKey.s)) {
        if (pos.y + rect.height < @as(f32, @floatFromInt(rl.getScreenHeight()))) {
            vel_ptr.get().y = PADDLE_SPEED;
        }
    } else if (rl.isKeyDown(rl.KeyboardKey.w)) {
        if (pos.y > 0) {
            vel_ptr.get().y = -PADDLE_SPEED;
        }
    } else {
        vel_ptr.get().y = 0;
    }
    if (rl.windowShouldClose()) {
        writer.write(ecs.AppEvents.AppExit{});
    }
}

fn updateEnemySpeed(q: Query(.{ .q = &.{ *Velocity, Position, Rect }, .with = &.{Enemy} })) void {
    const vel_ptr, const pos, const rect = q.single();
    const screen_height: f32 = @floatFromInt(rl.getScreenHeight());
    if (pos.y + rect.height > screen_height) {
        vel_ptr.get().y = -PADDLE_SPEED;
    }
    if (pos.y < 0) {
        vel_ptr.get().y = PADDLE_SPEED;
    }
}

fn randomInRange(rnd: std.Random, min: f32, max: f32) f32 {
    return min + rnd.float(f32) * (max - min);
}

fn createBall(commands: Commands, random: Resource(std.Random), q: Query(.{ .with = &.{Ball} })) void {
    if (q.len() != 0) {
        return;
    }
    const angle = randomInRange(random, std.math.pi * 3.0 / 4.0, std.math.pi * 5.0 / 4.0);
    const speed = BALL_MIN_SPEED + (random.float(f32) * (BALL_MAX_SPEED - BALL_MIN_SPEED));

    const width: f32 = @floatFromInt(rl.getScreenWidth());
    const height: f32 = @floatFromInt(rl.getScreenHeight());
    _ = commands.spawn()
        .add(Position{ .x = width / 2, .y = height / 2 })
        .add(Visible.Visible)
        // .add(Velocity{ .x = @cos(angle) * speed, .y = speed })
        .add(Velocity{ .x = @cos(angle) * speed, .y = @sin(angle) * speed })
        .add(Rect{ .width = BALL_SIDE, .height = BALL_SIDE })
        .add(Ball{});
}

fn flickerOffPaddles(q: Query(.{ .q = &.{*Visible}, .with = &.{Paddle} }), r: Removed(Ball)) void {
    if (r.empty()) return;
    r.clear();
    var iter = q.iter();
    while (iter.next()) |tuple| {
        const vis_ptr = tuple[0];
        vis_ptr.set(Visible.Hidden);
    }
}

fn flickerOnPaddles(q: Query(.{ .q = &.{*Visible}, .with = &.{Paddle} }), ball_is_back: Query(.{ .added = &.{Ball} })) void {
    if (ball_is_back.empty()) return;
    var iter = q.iter();
    while (iter.next()) |tuple| {
        const vis_ptr = tuple[0];
        vis_ptr.set(Visible.Visible);
    }
}

fn respawnBall(commands: Commands, r: Removed(Ball)) void {
    if (r.readOne()) |entt| {
        _ = commands.entity(entt)
            .add(Ball{});
    }
}

fn repositionBall(q: Query(.{ .q = &.{ *Position, *Velocity }, .added = &.{Ball} }), random: Resource(std.Random)) void {
    if (q.optSingle()) |data| {
        const pos_ptr, const vel_ptr = data;
        const angle = randomInRange(random, std.math.pi * 3.0 / 4.0, std.math.pi * 5.0 / 4.0);
        const speed = BALL_MIN_SPEED + (random.float(f32) * (BALL_MAX_SPEED - BALL_MIN_SPEED));

        const width: f32 = @floatFromInt(rl.getScreenWidth());
        const height: f32 = @floatFromInt(rl.getScreenHeight());

        pos_ptr.set(Position{ .x = width / 2, .y = height / 2 });
        vel_ptr.set(Velocity{ .x = @cos(angle) * speed, .y = @sin(angle) * speed });
    }
}

fn createPlayerPaddle(commands: Commands) void {
    _ = commands.spawn()
        .add(Position{ .x = 0, .y = 0 })
        .add(Rect{ .width = PADDLE_WIDTH, .height = PADDLE_HEIGHT })
        .add(Velocity{ .x = 0, .y = 0 })
        .add(Visible.Visible)
        .add(Paddle{})
        .add(Player{});
}

fn createEnemyPaddle(commands: Commands) void {
    // _ = commands.spawn()
    //     .add(Position{ .x = @as(f32, @floatFromInt(rl.getScreenWidth())) - PADDLE_WIDTH, .y = 0 })
    //     .add(Rect{ .width = PADDLE_WIDTH, .height = PADDLE_HEIGHT })
    //     .add(Visible.Visible)
    //     .add(Paddle{})
    //     .add(Enemy{});
    _ = commands.spawn()
        .add(Position{ .x = @as(f32, @floatFromInt(rl.getScreenWidth())) - PADDLE_WIDTH, .y = 0 })
        .add(Rect{ .width = PADDLE_WIDTH, .height = PADDLE_HEIGHT })
        .add(Velocity{ .y = PADDLE_SPEED, .x = 0 })
        .add(Visible.Visible)
        .add(Paddle{})
        .add(Enemy{});
}

fn startRender() void {
    rl.beginDrawing();
    rl.clearBackground(rl.Color.black);
}

fn endRender() void {
    rl.endDrawing();
}

fn renderRectangles(q: Query(.{ .q = &.{ Position, Rect, Visible } })) void {
    var iter = q.iter();
    while (iter.next()) |data| {
        const pos, const rect, const vis = data;
        if (vis == .Hidden) continue;
        rl.drawRectangleLinesEx(
            .{ .x = pos.x, .y = pos.y, .width = rect.width, .height = rect.height },
            2,
            rl.Color.white,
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
        .addSystem(.Startup, createPlayerPaddle)
        .addSystem(.Startup, createEnemyPaddle)
        .addSystem(.Startup, createBall)
        .addSystem(.FixedUpdate, respawnBall)
        .addSystem(.FixedUpdate, repositionBall)
        .addSystem(.FixedUpdate, checkTopBottomCollision)
        .addSystem(.FixedUpdate, checkPaddleBallCollision)
        .addSystem(.FixedUpdate, checkGoalCollision)
        .addSystem(.Update, handleInputs)
        .addSystem(.Update, flickerOnPaddles)
        .addSystem(.Update, flickerOffPaddles)
        .addSystem(.Update, reactGoalCollision)
        .addSystem(.Update, updateEnemySpeed)
        .addSystem(.Update, updatePositions)
        .addSystem(.Render, startRender)
        .addSystem(.Render, renderFPS)
        .addSystem(.Render, renderRectangles)
        .addSystem(.Render, renderScore)
        .addSystem(.Render, endRender)
        // .addConstraint(ConstraintBuilder.stageNumThreads(.Render, 1))
        .addConstraint(ConstraintBuilder.systemUseMainThread(.Render, startRender))
        .addConstraint(ConstraintBuilder.systemUseMainThread(.Render, renderRectangles))
        .addConstraint(ConstraintBuilder.systemUseMainThread(.Render, renderScore))
        .addConstraint(ConstraintBuilder.systemUseMainThread(.Render, renderFPS))
        .addConstraint(ConstraintBuilder.systemUseMainThread(.Render, endRender))
        .addConstraint(ConstraintBuilder.after(.Update, flickerOffPaddles, flickerOnPaddles))
        .addConstraint(ConstraintBuilder.globalFixedStepInterval(std.Io.Duration.fromNanoseconds(33_333_333))) // 30 FPS
        // .addConstraint(ConstraintBuilder.globalFixedStepInterval(std.Io.Duration.fromNanoseconds(16_666_666))) // 60 FPS
        .build(allocator, io);
    defer app.deinit();
    var prng = std.Random.DefaultPrng.init(blk: {
        // SAFETY: defined immediatly after
        var seed: u64 = undefined;
        io.random(std.mem.asBytes(&seed));
        break :blk seed;
    });
    app.insertResource(prng.random());
    app.insertResource(Score{});

    try app.run();
}
