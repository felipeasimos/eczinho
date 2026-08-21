const std = @import("std");

/// internal timer, used to update stage timestamp
pub const StageTimer = struct {
    now: std.Io.Timestamp,
    previous: *std.Io.Timestamp,
    pub fn init(io: std.Io, current: *std.Io.Timestamp) @This() {
        return .{
            .now = std.Io.Clock.awake.now(io),
            .previous = current,
        };
    }
    /// check if this timer is up to date with the latest time
    pub fn check(self: *const @This()) bool {
        return self.now.toMilliseconds() > self.previous.toMilliseconds();
    }
    /// update timer to now
    pub fn update(self: *const @This()) void {
        self.previous.* = self.now;
    }
    /// step update timer
    pub fn stepUpdate(self: *const @This(), step: std.Io.Duration) void {
        self.previous.* = self.previous.addDuration(step);
    }
    pub fn delta(self: *const @This()) Delta {
        const duration = self.previous.durationTo(self.now);
        return Delta.init(duration);
    }
};

/// user-facing Duration since last stage execution
pub const Delta = struct {
    duration: std.Io.Duration,
    pub fn init(duration: std.Io.Duration) @This() {
        return .{
            .duration = duration,
        };
    }
    /// return, as a float, the number of seconds since the last stage execution
    pub fn delta(self: *const @This(), comptime T: type) T {
        if (comptime @typeInfo(T) != .float) {
            @compileError("delta can only be returned as a float");
        }
        const milli: T = @floatFromInt(self.duration.toMilliseconds());
        return milli / std.time.ms_per_s;
    }
};
