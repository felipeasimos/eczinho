const std = @import("std");
const TypeStoreFactory = @import("../resource/type_store.zig").TypeStore;
const EventStoreFactory = @import("../event/event_store.zig").EventStore;
const RemovedLogFactory = @import("../removed/removed_log.zig").RemovedComponentsLog;
const SystemData = @import("../system/system_data.zig").SystemData;
const StageLabel = @import("stage_label.zig").StageLabel;
const StageTimer = @import("timers.zig").StageTimer;
const Delta = @import("timers.zig").Delta;
const Constraint = @import("../constraint/constraint.zig").Constraint;
const dag = @import("dag.zig");
const system = @import("../system/system.zig");
const event = @import("../event/event.zig");

pub const SchedulerOptions = struct {
    Context: type,
    Systems: []const type,
    /// associated with system in the same index
    Labels: []const StageLabel,
    Constraints: []const Constraint,
};

fn initSchedulerStages(
    comptime systems: []const type,
    comptime labels: []const StageLabel,
) std.EnumArray(StageLabel, []const type) {
    var stages = std.EnumArray(StageLabel, []const type).initFill(&.{});
    for (std.enums.values(StageLabel)) |label| {
        var stage_systems: []const type = &.{};
        for (systems, 0..) |sys, i| {
            if (labels[i] == label) {
                stage_systems = stage_systems ++ .{sys};
            }
        }
        stages.set(label, stage_systems);
    }
    return stages;
}

fn initSchedulerDAGs(
    StageSystems: std.EnumArray(StageLabel, []const type),
    Components: type,
    Resources: type,
    Events: type,
    Constraints: []const Constraint,
) std.EnumArray(
    StageLabel,
    ?type,
) {
    var stages = std.EnumArray(StageLabel, ?type).initFill(null);
    inline for (std.enums.values(StageLabel)) |label| {
        const num_threads = comptime Constraint.getStageNumThreads(Constraints, label);
        if (comptime num_threads > 1) {
            const systems = StageSystems.get(label);
            const LabelDAG = dag.DAG(systems, Components, Resources, Events, num_threads, Constraints);
            stages.set(label, LabelDAG);
        }
    }
    return stages;
}

pub fn Scheduler(comptime options: SchedulerOptions) type {
    return struct {
        pub const Components = options.Context.Components;
        pub const Entity = options.Context.Entity;
        pub const Resources = options.Context.Resources;
        pub const Events = options.Context.Events;
        pub const Systems = options.Systems;
        pub const DAG = dag.DAG;
        pub const Labels = options.Labels;
        pub const StageSystems = initSchedulerStages(Systems, Labels);
        pub const StageDAGs = initSchedulerDAGs(StageSystems, Components, Resources, Events, Constraints);
        pub const StepInterval: std.Io.Duration = Constraint.getGlobalFixedStepInterval(Constraints);
        pub const EventHasSimulationLifetime: bool = Constraint.getGlobalEventSimulationLifetime(Constraints);

        pub const World = options.Context.GetWorldType();
        pub const TypeStore = TypeStoreFactory(.{
            .TypeHasher = Resources,
        });
        pub const EventStore = EventStoreFactory(.{
            .Events = Events,
        });
        pub const RemovedLog = RemovedLogFactory(.{
            .Components = Components,
            .Entity = Entity,
        });
        pub const Constraints: []const Constraint = options.Constraints;
        const Sched = @This();

        world: *World,
        resource_store: *TypeStore,
        event_store: *EventStore,
        system_data: [Systems.len]SystemData,
        io: std.Io,
        stage_timers: std.EnumArray(StageLabel, std.Io.Timestamp) = .initFill(.zero),

        pub fn init(reg: *World, resource_store: *TypeStore, event_store: *EventStore, io: std.Io) !@This() {
            var new: @This() = .{
                .resource_store = resource_store,
                .world = reg,
                .event_store = event_store,
                // SAFETY: immediatly populated in the following lines
                .system_data = undefined,
                .io = io,
                .stage_timers = .initFill(std.Io.Clock.real.now(io).subDuration(StepInterval)),
            };
            inline for (Systems, 0..) |System, i| {
                new.system_data[i] = try System.initData(reg.allocator);
            }
            _ = try new.runStage(.Startup);
            try new.syncBarrier(true);
            return new;
        }

        pub fn deinit(self: *const @This(), allocator: std.mem.Allocator) void {
            for (self.system_data) |data| {
                data.deinit(allocator);
            }
        }

        fn getSystemIndex(comptime System: type) usize {
            inline for (Systems, 0..) |_, i| {
                if (comptime system.isSameSystem(Systems[i], System)) {
                    return i;
                }
            }

            @compileError(std.fmt.comptimePrint("System {} is not registered", .{System}));
        }

        fn getSystemData(self: *@This(), comptime System: type) *SystemData {
            return &self.system_data[getSystemIndex(System)];
        }

        fn syncBarrier(self: *@This(), swap_buffers: bool) !void {
            // swap event buffers
            if (swap_buffers) {
                self.event_store.swap();
            }
            // sync deferred changes
            try self.world.sync();
        }
        fn Runnable(comptime S: type) type {
            return struct {
                pub fn run(scheduler: *Sched, delta: Delta) std.Io.Cancelable!void {
                    const system_data_ptr = scheduler.getSystemData(S);
                    S.call(.{
                        .world = scheduler.world,
                        .type_store = scheduler.resource_store,
                        .event_store = scheduler.event_store,
                        .removed_logs = &scheduler.world.removed,
                        .io = scheduler.io,
                        .allocator = scheduler.world.allocator,
                        .system_data = system_data_ptr,
                        .delta = delta,
                    }) catch {
                        return error.Canceled;
                    };
                    system_data_ptr.last_run = scheduler.world.getTick();
                }
            };
        }
        fn runSystemsInParallel(self: *@This(), comptime systems: []const type, delta: Delta) !void {
            var group = std.Io.Group.init;
            // launch concurrent systems
            inline for (systems) |sys| {
                if (comptime !Constraint.getSystemUseMainThread(Constraints, sys)) {
                    try group.concurrent(self.io, Runnable(sys).run, .{ self, delta });
                }
            }
            // run systems that need to run in the main thread
            inline for (systems) |sys| {
                if (comptime Constraint.getSystemUseMainThread(Constraints, sys)) {
                    try Runnable(sys).run(self, delta);
                }
            }
            try group.await(self.io);
        }
        fn runSystem(self: *@This(), comptime sys: type, delta: Delta) !void {
            return Runnable(sys).run(self, delta);
        }
        fn runStageSequential(self: *@This(), comptime label: StageLabel, delta: Delta) !void {
            inline for (comptime StageSystems.get(label)) |sys| {
                try self.runSystem(sys, delta);
            }
        }
        fn runStageDAG(self: *@This(), comptime LabelDAG: type, delta: Delta) !void {
            inline for (comptime LabelDAG.ParallelGroups) |ParallelGroup| {
                try self.runSystemsInParallel(ParallelGroup.Systems, delta);
            }
        }
        fn runStageSystems(self: *@This(), comptime label: StageLabel, delta: Delta) !FrameExecutionInfo {
            if (comptime StageDAGs.get(label)) |LabelDAG| {
                try self.runStageDAG(LabelDAG, delta);
            } else {
                // if stage num_threads == 1, just run on the main thread
                // running just on the main threaded allows stuff like raylib/opengl
                // to work easily (useful for .Render stage)
                try self.runStageSequential(label, delta);
            }
            return .{};
        }

        pub const FrameExecutionInfo = struct {
            fixed_update_step_executed: bool = false,

            pub fn merge(self: *@This(), other: @This()) void {
                self.fixed_update_step_executed = self.fixed_update_step_executed or other.fixed_update_step_executed;
            }
        };

        /// run FixedUpdate until we catch up with the delta from the last frame
        fn runFixedUpdate(self: *@This(), stage_timer: StageTimer) !FrameExecutionInfo {
            var frame_exe_info: FrameExecutionInfo = .{};
            while (stage_timer.check(StepInterval)) {
                const res = try self.runStageSystems(.FixedUpdate, Delta.init(StepInterval));
                frame_exe_info.merge(res);
                stage_timer.stepUpdate(StepInterval);
                frame_exe_info.fixed_update_step_executed = true;
            }
            return frame_exe_info;
        }

        fn runStage(self: *@This(), comptime label: StageLabel) !FrameExecutionInfo {
            // create stage timer, with current time
            const stage_timer = StageTimer.init(self.io, self.stage_timers.getPtr(label));
            if (comptime label == .FixedUpdate) {
                // will update by steps
                return self.runFixedUpdate(stage_timer);
            } else {
                // will update to creation time of the timer
                defer stage_timer.update();
                return self.runStageSystems(label, stage_timer.delta());
            }
        }

        pub fn run(self: *@This()) !void {
            var frame_exe_info: FrameExecutionInfo = .{};
            inline for (comptime std.enums.values(StageLabel)[1..]) |label| {
                const res = try self.runStage(label);
                if (comptime StageSystems.get(.FixedUpdate).len > 0) {
                    frame_exe_info.merge(res);
                }
            }
            const swap_buffers = !(comptime EventHasSimulationLifetime) or
                frame_exe_info.fixed_update_step_executed;
            try self.syncBarrier(swap_buffers);
        }
    };
}
