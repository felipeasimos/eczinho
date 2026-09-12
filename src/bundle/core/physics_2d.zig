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

pub fn BundleContextConstructor(comptime Entity: type) BundleContext {
    return BundleContext.Builder.init()
        .addComponents(&.{ Velocity, SquareCollider, RectangleCollider, CircleCollider, ContactEventConstructor(Entity), Physical2DBody, Kinematic, Dynamic, Static, Mass, Material })
        .addEvents(&.{ContactEventConstructor(Entity)})
        .addResources(&.{*Physics2DEngine})
        .build();
}

pub fn BundleSystems(comptime AppContext: type) type {
    const Query = AppContext.Query;
    const Resource = AppContext.Resource;
    const Entity = AppContext.Entity;
    const EventWriter = AppContext.EventWriter;
    const EventReader = AppContext.EventReader;
    const ContactEvent = ContactEventConstructor(Entity);

    const SLOP: comptime_float = 0.01;
    const PERCENTAGE: comptime_float = 0.8;
    const BOUNCE_THRESHOLD: comptime_float = 0.01;

    return struct {
        pub const integrateLabel: StageLabel = .FixedUpdate;
        pub fn integrate(q: Query(.{ .q = &.{ *transform.Position, *Velocity }, .with = &.{Physical2DBody}, .without = &.{Static} }), engine: Resource(*Physics2DEngine), dt: Delta) !void {
            var iter = q.iter();
            while (iter.next()) |tuple| {
                const pos_mut, const vel_mut = tuple;
                const pos_ptr = pos_mut.getPtr();
                const vel_ptr = vel_mut.getPtr();
                try engine.integrate(pos_ptr, vel_ptr, dt);
            }
        }

        pub const detectPotentialCollisionsLabel: StageLabel = .FixedUpdate;
        pub fn detectPotentialCollisions(a: Query(.{ .q = &.{ transform.Position, SquareCollider, Entity }, .with = &.{ Physical2DBody, Mass, Material } }), b: Query(.{ .q = &.{ transform.Position, SquareCollider, Entity }, .with = &.{ Physical2DBody, Mass, Material } }), contact_event_writer: EventWriter(ContactEvent)) !void {
            var iter_a = a.iter();
            while (iter_a.next()) |tuple_a| {
                var iter_b = b.iter();
                while (iter_b.next()) |tuple_b| {
                    const pos_a, const collider_a: SquareCollider, const entt_a = tuple_a;
                    const pos_b, const collider_b: SquareCollider, const entt_b = tuple_b;
                    if (entt_a == entt_b) continue;
                    const aabb_a = collider_a.toAABB(pos_a);
                    const aabb_b = collider_b.toAABB(pos_b);
                    if (aabb_a.overlaps(aabb_b)) {
                        const overlap_x = @min(aabb_a.max_x, aabb_b.max_x) - @max(aabb_a.min_x, aabb_b.min_x);
                        const overlap_y = @min(aabb_a.max_y, aabb_b.max_y) - @max(aabb_a.min_y, aabb_b.min_y);
                        var contact = ContactEvent{
                            .entt_a = entt_a,
                            .entt_b = entt_b,
                            .penetration = 0,
                            .normal = vec2Zero(Normal),
                        };
                        const center_delta = vec2Sub(pos_b, pos_a);
                        if (overlap_x < overlap_y) {
                            contact.penetration = overlap_x;
                            contact.normal.x = if (center_delta.x >= 0) 1.0 else -1.0;
                        } else {
                            contact.penetration = overlap_y;
                            contact.normal.y = if (center_delta.y >= 0) 1.0 else -1.0;
                        }
                        contact_event_writer.write(contact);
                    }
                }
            }
        }
        pub const applyDisplacementLabel: StageLabel = .FixedUpdate;
        pub fn applyDisplacement(contact_reader: EventReader(ContactEvent), q: Query(.{ .q = &.{ *transform.Position, *Velocity, Mass, Material } })) !void {
            while (contact_reader.readOne()) |contact| {
                const tuple_a = q.get(contact.entt_a);
                const tuple_b = q.get(contact.entt_b);

                const pos_a_mut, const vel_a_mut, const mass_a: Mass, const mat_a: Material = tuple_a;

                const pos_a_ptr = pos_a_mut.getPtr();
                const vel_a_ptr = vel_a_mut.getPtr();

                const pos_b_mut, const vel_b_mut, const mass_b: Mass, const mat_b: Material = tuple_b;
                const pos_b_ptr = pos_b_mut.getPtr();
                const vel_b_ptr = vel_b_mut.getPtr();

                const total_mass = mass_a.inverse_mass + mass_b.inverse_mass;
                if (total_mass == 0) continue;

                // displacement
                const move_a = mass_a.inverse_mass / total_mass;
                const move_b = mass_b.inverse_mass / total_mass;

                const correction_depth = @max(contact.penetration - SLOP, 0.0);

                const correction = vec2Scale(contact.normal, correction_depth * PERCENTAGE);

                pos_a_ptr.* = vec2Sub(pos_a_ptr.*, vec2Scale(correction, move_a));
                pos_b_ptr.* = vec2Sub(pos_b_ptr.*, vec2Scale(correction, move_b));

                // velocity
                const relative_velocity = vec2Sub(vel_b_ptr.*, vel_a_ptr.*);
                const velocity_along_normal = vec2Dot(relative_velocity, contact.normal);
                if (velocity_along_normal > 0) {
                    continue;
                }
                const restitution = if (@abs(velocity_along_normal) < BOUNCE_THRESHOLD) 0.0 else @min(mat_a.restitution, mat_b.restitution);
                const impulse_magnitude = (-(1 + restitution) * velocity_along_normal) / total_mass;
                const impulse = vec2Scale(contact.normal, impulse_magnitude);
                vel_a_ptr.* = vec2Sub(vel_a_ptr.*, vec2Scale(impulse, mass_a.inverse_mass));
                vel_b_ptr.* = vec2Sub(vel_b_ptr.*, vec2Scale(impulse, mass_b.inverse_mass));
            }
        }
    };
}

pub const Velocity = struct {
    x: f32,
    y: f32,
    /// angular velocity
    radians: f32,
};
pub const Normal = struct {
    x: f32,
    y: f32,
};
pub const Force = struct {
    x: f32,
    y: f32,
    // angular force
    radians: f32,
};
pub const Mass = struct {
    inverse_mass: f32,
    inverse_inertia: f32,
};
/// with center at Position
pub const CircleCollider = struct {
    radians: f32,
};
/// with center at Position
pub const SquareCollider = struct {
    half_size: f32,

    pub fn toAABB(self: @This(), pos: transform.Position) AABB {
        return .{
            .min_x = pos.x - self.half_size,
            .min_y = pos.y - self.half_size,
            .max_x = pos.x + self.half_size,
            .max_y = pos.y + self.half_size,
        };
    }
};
/// with center at Position
pub const RectangleCollider = struct {
    half_height: f32,
    half_width: f32,
};
pub const Material = struct {
    friction: f32,
    /// 0 -> no bounce
    /// 1 -> perfectly elastic
    restitution: f32,
    density: f32,
};
/// every Kinematic, Dynamic or Static body should have this tag
pub const Physical2DBody = struct {};
/// Your code should only set the velocity, not the position
pub const Kinematic = struct {};
/// Respond to collisions
/// Your code shouldn't set the velocity or position, only apply forces
pub const Dynamic = struct {};
/// doesn't move
pub const Static = struct {};

pub fn ContactEventConstructor(comptime Entity: type) type {
    return struct {
        entt_a: Entity,
        entt_b: Entity,
        normal: Normal,
        penetration: f32,
    };
}

pub const AABB = struct {
    min_x: f32,
    min_y: f32,
    max_x: f32,
    max_y: f32,

    pub fn overlaps(self: @This(), other: @This()) bool {
        return self.min_x < other.max_x and
            self.max_x > other.min_x and
            self.min_y < other.max_y and
            self.max_y > other.min_y;
    }
};
pub const CollisionMask = struct {
    mask: u32,
};

pub const Physics2DEngine = struct {
    gravity: f32,
    pub fn init(gravity: f32) @This() {
        return .{ .gravity = gravity };
    }
    pub fn integrate(self: *@This(), pos_ptr: *transform.Position, vel_ptr: *Velocity, dt: Delta) !void {
        vel_ptr.*.y += self.gravity * dt.delta(f32);
        pos_ptr.*.x += vel_ptr.*.x * dt.delta(f32);
        pos_ptr.*.y += vel_ptr.*.y * dt.delta(f32);
    }
};

fn vec2Add(a: anytype, b: anytype) @TypeOf(a) {
    var new = a;
    new.x += b.x;
    new.y += b.y;
    return new;
}

fn vec2Sub(a: anytype, b: anytype) @TypeOf(a) {
    var new = a;
    new.x -= b.x;
    new.y -= b.y;
    return new;
}

fn vec2Scale(a: anytype, b: anytype) @TypeOf(a) {
    var new = a;
    new.x *= b;
    new.y *= b;
    return new;
}

fn vec2Dot(a: anytype, b: anytype) @FieldType(@TypeOf(a), "x") {
    return a.x * b.x + a.y * b.y;
}

fn vec2MagnitudeSquared(a: anytype) @FieldType(@TypeOf(a), "x") {
    return a.x * a.x + a.y * a.y;
}

fn vec2Magnitude(a: anytype) @FieldType(@TypeOf(a), "x") {
    return @sqrt(a.x * a.x + a.y * a.y);
}

fn vec2Zero(T: type) T {
    var new: T = undefined;
    new.x = 0;
    new.y = 0;
    return new;
}
