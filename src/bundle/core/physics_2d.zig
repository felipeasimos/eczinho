//TODO:
//keep contact inside physics engine, not as an event
//Refactor Contact — stop storing stale penetration; recompute it from current positions.
//Solver iterations — resolve all contacts multiple times per fixed update.
//Fix/update the simulation order — settle on a proper integrate → detect → solve pipeline.
//Friction — prevent objects from sliding indefinitely.
//Better positional correction — introduce slop + partial correction properly.
//Multiple-contact stability — make stacks of squares behave well.
//Sleeping — stop solving bodies that have been stationary for a while.
//Broad phase — replace the N² collision-pair check with a spatial structure.
//Collision events — distinguish Enter, Stay, and Exit rather than just emitting every detected collision.
//CCD — prevent fast-moving squares from tunneling through each other.

const BundleContext = @import("../bundle.zig").BundleContext;
const Bundle = @import("../bundle.zig").Bundle;
const transform = @import("transform_2d.zig");
const StageLabel = @import("../../scheduler/stage_label.zig").StageLabel;
const Delta = @import("../../scheduler/timers.zig").Delta;
const std = @import("std");

pub const Physics2D = Bundle{
    .ContextConstructor = BundleContextConstructor,
    .SystemsConstructor = BundleSystems,
};

/// Your code should only set the velocity, not the position
pub const Kinematic = struct {};
/// Respond to collisions
/// Your code shouldn't set the velocity or position, only apply forces
pub const Dynamic = struct {};
/// doesn't move
pub const Static = struct {};

pub const CircleCollider = struct {};

pub const Material = struct {
    friction: f32,
    /// 0 -> no bounce
    /// 1 -> perfectly elastic
    restitution: f32,
    density: f32,
};

pub const Velocity = struct { x: f32, y: f32, radians: f32 };
pub const Force = struct { x: f32 = 0, y: f32 = 0, radians: f32 = 0 };
pub const Mass = struct { inverse_mass: f32, inverse_inertia: f32 };

pub fn BundleContextConstructor(comptime Entity: type) BundleContext {
    const Physics2DEngine = Physics2DEngineConstructor(Entity);
    return BundleContext.Builder.init()
        .addComponents(&.{ Square, CircleCollider, Kinematic, Dynamic, Static, Material, Velocity, Force, Mass })
        .addResources(&.{*Physics2DEngine})
        .build();
}

pub fn BundleSystems(comptime AppContext: type) type {
    const Query = AppContext.Query;
    const Resource = AppContext.Resource;
    const Entity = AppContext.Entity;
    const Physics2DEngine = Physics2DEngineConstructor(Entity);

    return struct {
        fn integrate(q: anytype, engine: Resource(*Physics2DEngine), dt: Delta) !void {
            var iter = q.iter();
            while (iter.next()) |tuple| {
                const pos_mut, const vel_mut, const force_mut, const mass = tuple;
                const pos_ptr = pos_mut.getPtr();
                const vel_ptr = vel_mut.getPtr();
                const force_ptr = force_mut.getPtr();
                try engine.integrateVelocity(vel_ptr, force_ptr, mass, dt);
                try engine.integratePosition(pos_ptr, vel_ptr.*, dt);
            }
        }
        pub const integrateKinematicLabel: StageLabel = .FixedUpdate;
        pub fn integrateKinematic(q: Query(.{ .q = &.{ *transform.Position, *Velocity, *Force, Mass }, .with = &.{Kinematic}, .without = &.{Static} }), engine: Resource(*Physics2DEngine), dt: Delta) !void {
            try integrate(q, engine, dt);
        }
        pub const integrateDynamicLabel: StageLabel = .FixedUpdate;
        pub fn integrateDynamic(q: Query(.{ .q = &.{ *transform.Position, *Velocity, *Force, Mass }, .with = &.{Dynamic}, .without = &.{Static} }), engine: Resource(*Physics2DEngine), dt: Delta) !void {
            try integrate(q, engine, dt);
        }
    };
}

pub const AABB = struct {
    min: [2]f32,
    max: [2]f32,

    pub fn merge(a: AABB, b: AABB) AABB {
        var out: AABB = undefined;
        inline for (0..2) |i| {
            out.min[i] = @min(a.min[i], b.min[i]);
            out.max[i] = @max(a.max[i], b.max[i]);
        }
        return out;
    }

    /// Perimeter, the 2D analogue of surface area.
    pub fn surfaceArea(self: AABB) f32 {
        const dx = self.max[0] - self.min[0];
        const dy = self.max[1] - self.min[1];
        return 2 * (dx + dy);
    }
};

pub const ShapeKind = enum(u1) {
    Square,
    Circle,
};

pub const ShapeRef = struct {
    kind: ShapeKind,
    index: usize,
};

pub fn ColliderConstructor(comptime Entity: type) type {
    return struct {
        shape_ref: ShapeRef,
        entity: Entity,
    };
}

pub const Circle = struct {
    radius: f32,
    pub fn toAABB(self: @This(), pos: transform.Position) AABB {
        return .{
            .min = .{ pos.x - self.radius, pos.y - self.radius },
            .max = .{ pos.x + self.radius, pos.y + self.radius },
        };
    }
};
/// with center at Position
pub const Square = struct {
    half_size: f32,

    pub fn toAABB(self: @This(), pos: transform.Position) AABB {
        return .{
            .min = .{ pos.x - self.half_size, pos.y - self.half_size },
            .max = .{ pos.x + self.half_size, pos.y + self.half_size },
        };
    }
};

pub const Contact = struct {
    pub const Normal = struct { x: f32 = 0, y: f32 = 0 };
    collider_a: usize,
    collider_b: usize,
    normal: Normal,
    penetration_depth: f32,
};

pub const Shapes = struct {
    circles: std.ArrayList(Circle) = .empty,
    squares: std.ArrayList(Square) = .empty,

    pub const empty: @This() = .{};
};

pub fn Physics2DEngineConstructor(comptime Entity: type) type {
    const Collider = ColliderConstructor(Entity);
    const GRAVITY = 50;
    return struct {
        broad_phase: BVH = .empty,
        contacts: std.ArrayList(Contact) = .empty,
        colliders: std.ArrayList(Collider) = .empty,
        shapes: Shapes = .empty,

        pub fn init() @This() {
            return .{};
        }
        pub fn integrateVelocity(self: *@This(), vel_ptr: *Velocity, final_force: *Force, mass: Mass, dt: Delta) !void {
            _ = self;
            vel_ptr.*.x += (final_force.*.x * mass.inverse_mass) * dt.delta(f32);
            vel_ptr.*.y += ((final_force.*.y * mass.inverse_mass) + GRAVITY) * dt.delta(f32);
            final_force.* = Force{};
        }
        pub fn integratePosition(self: *@This(), pos_ptr: *transform.Position, vel: Velocity, dt: Delta) !void {
            _ = self;
            pos_ptr.*.x += vel.x * dt.delta(f32);
            pos_ptr.*.y += vel.y * dt.delta(f32);
        }
        pub fn writeContact(self: *@This(), allocator: std.mem.Allocator, contact: Contact) !void {
            try self.contacts.append(allocator, contact);
        }
    };
}
