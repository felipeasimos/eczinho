const std = @import("std");
const Table = @import("table.zig").Table;
const types = @import("../../types.zig");

pub const TablesConfig = struct {
    InitialSize: usize = 0,
};

pub const TablesOptions = struct {
    Entity: type,
    Components: type,
    Config: TablesConfig = .{},
};

fn CreateComponentArraysTupleType(
    comptime options: TablesOptions,
    comptime dense_components: options.Components,
) type {
    var field_types: [dense_components.len()]type = undefined;
    var iter = comptime dense_components.iterator();
    var i = 0;
    inline while (iter.nextTypeId()) |tid| {
        const Component = options.Components.getType(tid);
        // don't even create fields for ZSTs with no metadata
        if (!options.Components.DenseOccupiesSpaceComponents.has(Component)) continue;

        const Type = Table(.{
            .Components = options.Components,
            .Component = Component,
        });
        field_types[i] = Type;
        i += 1;
    }
    return @Tuple(&field_types);
}

pub fn TablesFactory(comptime options: TablesOptions) type {
    const dense_components = options.Components
        .initFull()
        .applyStorageTypeMask(.Dense)
        .applyOccupiesSpaceMask();
    const ComponentArrays = CreateComponentArraysTupleType(options, dense_components);
    const ComponentArraysLen = @typeInfo(ComponentArrays).@"struct".field_types.len;

    const EmptyArrays = EmptyArrays: {
        // SAFETY: filled immediatly after
        var sets: ComponentArrays = undefined;
        for (0..ComponentArraysLen) |i| {
            sets[i] = .empty;
        }
        break :EmptyArrays sets;
    };
    return struct {
        const Entity = options.Entity;
        const Components = options.Components;
        pub const Storage = @This();
        pub const StorageAddress = struct { *@This(), usize };
        pub const RemovalResult = struct {
            usize,
            usize,
        };
        pub const Tables = @This();
        tables: ComponentArrays = EmptyArrays,
        entities: std.ArrayList(Entity) = .empty,
        signature: Components,
        count: usize = 0,

        pub inline fn init(allocator: std.mem.Allocator, signature: Components) !@This() {
            var new = @This(){
                .signature = signature.intersection(comptime Components.DenseOccupiesSpaceComponents),
            };
            if (comptime options.Config.InitialSize != 0) {
                new.entities.ensureTotalCapacity(allocator, options.Config.InitialSize);
                comptime var iter = Components.DenseOccupiesSpaceComponents.iterator();

                inline while (comptime iter.nextTypeId()) |tid| {
                    const Component = comptime Components.getType(tid);
                    if (new.signature.has(Component)) {
                        const table_index = comptime getTableIndex(Component);
                        const table = &new.tables[table_index];
                        try table.ensureTotalCapacity(allocator, options.Config.InitialSize);
                    }
                }
            }
            return new;
        }
        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            inline for (0..ComponentArraysLen) |i| {
                self.tables[i].deinit(allocator);
            }
            self.entities.deinit(allocator);
        }

        fn getTableIndex(tid_or_component: anytype) usize {
            if (comptime @TypeOf(tid_or_component) == type) {
                if (!comptime Components.DenseOccupiesSpaceComponents.has(tid_or_component)) {
                    @compileError("Shouldn't reach this code line during comptime: '" ++
                        @typeName(tid_or_component) ++
                        "' Component is not dense, or is a ZST with no metadata attached");
                }
            }
            return Components.DenseOccupiesSpaceComponents.getIndexInSet(tid_or_component);
        }
        fn GetTableResultType(comptime Component: type) type {
            const index = getTableIndex(Component);
            return @typeInfo(ComponentArrays).@"struct".field_types[index];
        }
        inline fn getTable(self: *@This(), comptime Component: type) *GetTableResultType(Component) {
            const index = comptime getTableIndex(Component);
            return &self.tables[index];
        }
        pub fn len(self: *const @This()) usize {
            return self.entities.items.len;
        }
        pub fn reserve(self: *@This(), allocator: std.mem.Allocator, entt: Entity) !StorageAddress {
            const index = self.len();
            try self.entities.append(allocator, entt);
            comptime var iter = Components.DenseOccupiesSpaceComponents.iterator();
            inline while (comptime iter.nextTypeId()) |tid| {
                const Component = comptime Components.getType(tid);
                if (self.signature.has(Component)) {
                    const table = self.getTable(Component);
                    try table.reserve(allocator);
                }
            }
            return .{ self, index };
        }
        pub fn remove(self: *@This(), allocator: std.mem.Allocator, index: usize) !?RemovalResult {
            std.debug.assert(index < self.len());
            _ = allocator;
            if (comptime Components.Len == 0) return null;
            comptime var iter = Components.DenseOccupiesSpaceComponents.iterator();
            inline while (comptime iter.nextTypeId()) |tid| {
                const Component = comptime Components.getType(tid);
                if (self.signature.has(Component)) {
                    const table = self.getTable(Component);
                    std.debug.assert(table.contains(index));
                    table.remove(index);
                }
            }

            defer _ = self.entities.swapRemove(index);

            if (index == self.entities.items.len - 1) return null;
            const swapped_entt = self.entities.items[self.entities.items.len - 1];
            return .{ swapped_entt.index, index };
        }
        pub inline fn getComponentWithTypeId(self: *@This(), tid: Components.ComponentTypeId, index: usize) []u8 {
            if (comptime ComponentArraysLen == 0) return &.{};
            const table_index = getTableIndex(tid);
            return switch (table_index) {
                inline 0...(ComponentArraysLen - 1) => |table_idx| ret: {
                    const slice = self.tables[table_idx].get(index);
                    break :ret @alignCast(std.mem.asBytes(slice));
                },
                else => @panic("invalid component type id for table storage"),
            };
        }
        pub fn get(self: *@This(), comptime Component: type, index: usize) *Component {
            const table = self.getTable(Component);
            std.debug.assert(table.contains(index));
            return table.get(index);
        }
        pub inline fn contains(self: *@This(), comptime Component: type, entt: Entity, index: usize) bool {
            if (index < self.entities.items.len and self.signature.has(Component)) {
                return self.entities.items[index] == entt;
            }
            return false;
        }
        pub fn getConst(self: *@This(), comptime Component: type, index: usize) Component {
            if (comptime Component == Entity) {
                return self.entities.items[index];
            }
            const table = self.getTable(Component);
            std.debug.assert(table.contains(index));
            return table.getConst(index);
        }
        pub fn getAddedArray(self: *@This(), tid: anytype) []types.Tick {
            if (comptime ComponentArraysLen == 0) return &.{};
            const table_index = getTableIndex(tid);
            return switch (table_index) {
                inline 0...(ComponentArraysLen - 1) => |table_idx| ret: {
                    const table = &self.tables[table_idx];
                    const Component = @TypeOf(table.*).Component;
                    if (comptime Components.hasAddedMetadata(Component)) {
                        break :ret table.getAddedArray();
                    }
                    break :ret &.{};
                },
                else => @panic("invalid component type id for table storage"),
            };
        }
        pub inline fn getAdded(self: *@This(), tid: anytype, index: usize) *types.Tick {
            return &self.getAddedArray(tid)[index];
        }
        pub fn getChangedArray(self: *@This(), tid: anytype) []types.Tick {
            if (comptime ComponentArraysLen == 0) return &.{};
            const table_index = getTableIndex(tid);
            return switch (table_index) {
                inline 0...(ComponentArraysLen - 1) => |table_idx| ret: {
                    const table = &self.tables[table_idx];
                    const Component = @TypeOf(table.*).Component;
                    if (comptime Components.hasChangedMetadata(Component)) {
                        break :ret table.getChangedArray();
                    }
                    break :ret &.{};
                },
                else => @panic("invalid component type id for table storage"),
            };
        }
        pub inline fn getChanged(self: *@This(), tid: anytype, index: usize) *types.Tick {
            return &self.getChangedArray(tid)[index];
        }

        pub const Iterator = struct {
            index: usize = 0,
            tables: *Tables,
            pub fn init(tables: *Tables) @This() {
                return .{
                    .tables = tables,
                };
            }
            pub fn next(self: *@This()) ?StorageAddress {
                if (self.index == self.tables.len()) return null;
                const ret = self.index;
                self.index += 1;
                return .{ self.tables, ret };
            }
            pub fn peek(self: *@This()) ?StorageAddress {
                if (self.index == self.tables.len()) return null;
                return .{ self.tables, self.index };
            }
        };
    };
}
