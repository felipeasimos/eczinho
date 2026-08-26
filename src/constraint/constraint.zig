const std = @import("std");
const StageLabel = @import("../scheduler/stage_label.zig").StageLabel;
const system = @import("../system/system.zig");

pub const SystemConstraint = union(enum) {
    num_threads: usize,
    comes_after: type,
    use_main_thread: void,
};

pub const StageConstraint = union(enum) {
    max_num_threads: usize,
};

pub const GlobalConstraint = union(enum) {
    fixed_step_interval: std.Io.Duration,
    event_simulation_lifetime: bool,
};

pub const Constraint = union(enum) {
    pub fn Builder(comptime Context: type) type {
        return struct {
            /// set events to only expire when at least one fixed update step has ran
            pub fn globalEventSimulationLifetime() Constraint {
                return .{ .global = .{
                    .constraint = .{
                        .event_simulation_lifetime = true,
                    },
                } };
            }
            /// the step interval used for the FixedUpdate stage
            pub fn globalFixedStepInterval(duration: std.Io.Duration) Constraint {
                return .{ .global = .{
                    .constraint = .{
                        .fixed_step_interval = duration,
                    },
                } };
            }
            /// will use only main thread without multithreading overhead if set to 1
            pub fn stageNumThreads(comptime stage: StageLabel, comptime n: usize) Constraint {
                return .{ .stage = .{
                    .stage = stage,
                    .constraint = .{ .max_num_threads = n },
                } };
            }
            pub fn systemNumThreads(comptime stage: StageLabel, comptime function: anytype, comptime n: usize) Constraint {
                return .{ .system = .{
                    .system = system.System(function, Context, stage),
                    .constraint = .{ .max_num_threads = n },
                } };
            }
            /// calling systemNumThreads to set the number of threads to 1 is redudant
            pub fn systemUseMainThread(comptime stage: StageLabel, comptime function: anytype) Constraint {
                return .{ .system = .{
                    .system = system.System(function, Context, stage),
                    .constraint = .use_main_thread,
                } };
            }
            pub fn after(comptime stage: StageLabel, comptime functionA: anytype, comptime functionB: anytype) Constraint {
                return .{ .system = .{
                    .system = system.System(functionA, Context, stage),
                    .constraint = .{ .comes_after = system.System(functionB, Context, stage) },
                } };
            }
        };
    }

    global: struct {
        constraint: GlobalConstraint,
    },
    system: struct {
        system: type,
        constraint: SystemConstraint,
    },
    stage: struct {
        stage: StageLabel,
        constraint: StageConstraint,
    },
    pub fn getGlobalEventSimulationLifetime(comptime constraints: []const @This()) bool {
        inline for (constraints) |constraint| {
            switch (constraint) {
                .global => |g| {
                    switch (g.constraint) {
                        .event_simulation_lifetime => |e| return e,
                        else => {},
                    }
                },
                else => {},
            }
        }
        return false;
    }
    pub fn getGlobalFixedStepInterval(comptime constraints: []const @This()) std.Io.Duration {
        inline for (constraints) |constraint| {
            switch (constraint) {
                .global => |g| {
                    switch (g.constraint) {
                        .fixed_step_interval => |d| return d,
                        else => {},
                    }
                },
                else => {},
            }
        }
        return std.Io.Duration.fromNanoseconds(33_333_333); // 30 FPS
    }
    pub fn getStageNumThreads(comptime constraints: []const @This(), comptime stage: StageLabel) usize {
        inline for (constraints) |constraint| {
            switch (constraint) {
                .stage => |st| if (st.stage == stage) {
                    switch (st.constraint) {
                        .max_num_threads => |n| return n,
                    }
                },
                else => {},
            }
        }
        return 4;
    }
    pub fn getSystemUseMainThread(comptime constraints: []const @This(), comptime sys: type) bool {
        inline for (constraints) |constraint| {
            switch (constraint) {
                .system => |s| if (system.isSameSystem(sys, s.system)) {
                    switch (s.constraint) {
                        .use_main_thread => return true,
                        else => {},
                    }
                },
                else => {},
            }
        }
        return false;
    }
};
