//! Minimal Zig NIF runtime surface used by generated native adapters.
//!
//! The BEAM C API is imported only by this module. NIF implementations import
//! `zig_nif`, so their source cannot accidentally call raw `enif_*` functions.
//!
//! Lifetime rules for this module:
//! - A `Term` belongs to the environment that created it and is valid only
//!   until the current NIF call returns.
//! - A slice returned by `binarySlice` borrows BEAM-owned memory and is valid
//!   only for the current call.
//! - `copyBinary` creates a new BEAM-owned binary that is returned as a term.
//! - `Resource.create` transfers a value into BEAM-managed storage. Its
//!   destructor receives only `*T`; it cannot receive an environment or call
//!   the BEAM through this module.
//!
//! Zig cannot prevent every native bug. In particular, a safety panic in
//! native handler code may terminate the VM. Decode helpers return errors for
//! untrusted terms so generated boundary code does not depend on safety panics
//! for input validation.

const std = @import("std");
const builtin = @import("builtin");
const beam = @import("beam");

pub const Term = beam.ERL_NIF_TERM;
pub const Entry = beam.ErlNifEntry;

/// Errors that a NIF call handler may return. The generated C-ABI adapter maps
/// `BadArg` to `enif_make_badarg` and `OutOfMemory` to an `enomem` exception.
pub const CallError = error{ BadArg, OutOfMemory };

/// Errors that the native load callback may return. Any error causes NIF
/// loading to fail before the module becomes callable.
pub const LoadError = error{ ManifestMismatch, ResourceRegistrationFailed, OutOfMemory };

/// An environment valid for one NIF call or load callback.
pub const Env = struct {
    raw: ?*beam.ErlNifEnv,

    pub fn atom(self: Env, comptime name: [:0]const u8) Term {
        return beam.enif_make_atom(self.raw, name.ptr);
    }

    pub fn integer(self: Env, value: i64) Term {
        return beam.enif_make_int64(self.raw, value);
    }

    pub fn tuple2(self: Env, first: Term, second: Term) Term {
        return beam.enif_make_tuple2(self.raw, first, second);
    }

    pub fn tuple3(self: Env, first: Term, second: Term, third: Term) Term {
        return beam.enif_make_tuple3(self.raw, first, second, third);
    }
};

fn applyCallError(env: Env, err: CallError) Term {
    return switch (err) {
        error.BadArg => beam.enif_make_badarg(env.raw),
        error.OutOfMemory => beam.enif_raise_exception(env.raw, env.atom("enomem")),
    };
}

/// Decode a signed 64-bit integer. Non-integers and out-of-range integers are
/// rejected without relying on Zig safety checks.
pub fn integerValue(env: Env, term: Term) CallError!i64 {
    var value: i64 = undefined;
    if (beam.enif_get_int64(env.raw, term, &value) == 0) return error.BadArg;
    return value;
}

/// Borrow the bytes of a BEAM binary for the duration of the current call.
/// Iolists and non-binaries are rejected. The returned slice must not escape
/// the call that produced it.
pub fn binarySlice(env: Env, term: Term) CallError![]const u8 {
    var binary: beam.ErlNifBinary = .{};
    if (beam.enif_inspect_binary(env.raw, term, &binary) == 0) return error.BadArg;
    if (binary.size == 0) return &[_]u8{};
    return binary.data[0..binary.size];
}

/// Allocate a new BEAM binary, copy `bytes` into it, and return it as a term.
pub fn copyBinary(env: Env, bytes: []const u8) CallError!Term {
    var output: beam.ErlNifBinary = .{};
    if (beam.enif_alloc_binary(bytes.len, &output) == 0) return error.OutOfMemory;
    if (bytes.len != 0) {
        @memcpy(output.data[0..bytes.len], bytes);
    }
    return beam.enif_make_binary(env.raw, &output);
}

/// Return whether `term` is a BEAM map.
pub fn isMap(env: Env, term: Term) bool {
    return beam.enif_is_map(env.raw, term) != 0;
}

/// Compare a binary field in a map with expected bytes without exposing the
/// map value beyond the call. Used by generated load-manifest validation.
pub fn mapBinaryEquals(
    env: Env,
    map: Term,
    comptime key: [:0]const u8,
    expected: []const u8,
) bool {
    return mapBinaryEqualsKey(env, map, env.atom(key), expected);
}

/// Compare an integer field in a map with an expected value.
pub fn mapIntEquals(
    env: Env,
    map: Term,
    comptime key: [:0]const u8,
    expected: i64,
) bool {
    return mapIntEqualsKey(env, map, env.atom(key), expected);
}

/// Runtime-key variant of `mapBinaryEquals`. The key may be any term (atom,
/// binary, integer, ...), so test surfaces can compare maps whose keys are not
/// known at compile time. The comptime version above remains the manifest path.
pub fn mapBinaryEqualsKey(env: Env, map: Term, key: Term, expected: []const u8) bool {
    var value: Term = undefined;
    if (beam.enif_get_map_value(env.raw, map, key, &value) == 0) return false;
    var binary: beam.ErlNifBinary = .{};
    if (beam.enif_inspect_binary(env.raw, value, &binary) == 0) return false;
    if (binary.size != expected.len) return false;
    if (binary.size == 0) return true;
    return std.mem.eql(u8, binary.data[0..binary.size], expected);
}

/// Runtime-key variant of `mapIntEquals`.
pub fn mapIntEqualsKey(env: Env, map: Term, key: Term, expected: i64) bool {
    var value: Term = undefined;
    if (beam.enif_get_map_value(env.raw, map, key, &value) == 0) return false;
    var actual: i64 = undefined;
    if (beam.enif_get_int64(env.raw, value, &actual) == 0) return false;
    return actual == expected;
}

/// A BEAM mutex with an explicit lock guard.
pub const Mutex = struct {
    raw: *beam.ErlNifMutex,

    pub fn create(comptime name: [:0]const u8) CallError!Mutex {
        const raw = beam.enif_mutex_create(@constCast(name.ptr)) orelse return error.OutOfMemory;
        return .{ .raw = raw };
    }

    /// Destroy the mutex. Only valid when no holder or waiter exists; resource
    /// destructors are the intended call site.
    pub fn destroy(self: Mutex) void {
        beam.enif_mutex_destroy(self.raw);
    }

    pub fn lock(self: *Mutex) LockGuard {
        beam.enif_mutex_lock(self.raw);
        return .{ .mutex = self };
    }
};

pub const LockGuard = struct {
    mutex: *Mutex,

    pub fn unlock(self: *LockGuard) void {
        beam.enif_mutex_unlock(self.mutex.raw);
    }
};

/// Declare a BEAM resource type for `T`.
///
/// `destroy` is called by the BEAM when the last term referencing a resource is
/// gone. It receives only `*T`, so destructor code has no environment through
/// which it could call back into the BEAM. Destructors must not block.
pub fn Resource(comptime T: type, comptime destroy: fn (*T) void) type {
    return struct {
        raw: *beam.ErlNifResourceType,

        const Self = @This();

        fn cDestructor(env: ?*beam.ErlNifEnv, raw_ptr: ?*anyopaque) callconv(.c) void {
            _ = env;
            const ptr = raw_ptr orelse return;
            destroy(@ptrCast(@alignCast(ptr)));
        }

        /// Register the resource type with the VM. Call from the load callback
        /// only after any manifest validation has succeeded.
        pub fn open(env: Env, comptime name: [:0]const u8) LoadError!Self {
            var init: beam.ErlNifResourceTypeInit = .{
                .dtor = cDestructor,
                .members = 1,
            };
            var tried: beam.ErlNifResourceFlags = 0;
            const flags: beam.ErlNifResourceFlags =
                @intCast(beam.ERL_NIF_RT_CREATE | beam.ERL_NIF_RT_TAKEOVER);
            const raw_type = beam.enif_init_resource_type(
                env.raw,
                name.ptr,
                &init,
                flags,
                &tried,
            ) orelse return error.ResourceRegistrationFailed;
            return .{ .raw = raw_type };
        }

        /// Move `value` into BEAM-managed storage and return a resource term.
        pub fn create(self: Self, env: Env, value: T) CallError!Term {
            const raw_ptr = beam.enif_alloc_resource(self.raw, @sizeOf(T)) orelse
                return error.OutOfMemory;
            const typed: *T = @ptrCast(@alignCast(raw_ptr));
            typed.* = value;
            const term = beam.enif_make_resource(env.raw, raw_ptr);
            beam.enif_release_resource(raw_ptr);
            return term;
        }

        /// Return a pointer to resource data only when `term` is a resource of
        /// this exact type. The pointer remains owned by the resource and must
        /// not be retained after the term becomes unreachable.
        pub fn get(self: Self, env: Env, term: Term) ?*T {
            var raw_ptr: ?*anyopaque = null;
            if (beam.enif_get_resource(env.raw, term, self.raw, &raw_ptr) == 0) return null;
            const ptr = raw_ptr orelse return null;
            return @ptrCast(@alignCast(ptr));
        }
    };
}

pub const Schedule = enum {
    normal,
    dirty_cpu,
    dirty_io,
};

fn scheduleFlags(comptime schedule: Schedule) c_uint {
    return switch (schedule) {
        .normal => 0,
        .dirty_cpu => @intCast(beam.ERL_NIF_DIRTY_JOB_CPU_BOUND),
        .dirty_io => @intCast(beam.ERL_NIF_DIRTY_JOB_IO_BOUND),
    };
}

/// A NIF handler receives an environment and exactly its declared number of
/// arguments. Argument decoding returns errors instead of invoking safety
/// checks on malformed terms.
pub const Handler = fn (Env, []const Term) CallError!Term;

pub const FnType = *const fn (
    ?*beam.ErlNifEnv,
    c_int,
    [*c]const Term,
) callconv(.c) Term;

fn wrapFunction(comptime arity: usize, comptime handler: Handler) FnType {
    const Impl = struct {
        fn call(
            raw_env: ?*beam.ErlNifEnv,
            argc: c_int,
            argv: [*c]const Term,
        ) callconv(.c) Term {
            const env = Env{ .raw = raw_env };
            if (argc < 0) return applyCallError(env, error.BadArg);
            if (@as(usize, @intCast(argc)) != arity) return applyCallError(env, error.BadArg);
            const args: []const Term = argv[0..arity];
            return handler(env, args) catch |err| applyCallError(env, err);
        }
    };
    return &Impl.call;
}

pub const NifDef = struct {
    name: [:0]const u8,
    arity: c_uint,
    fptr: FnType,
    schedule: Schedule,
};

pub fn nif(
    comptime name: [:0]const u8,
    comptime arity: usize,
    comptime handler: Handler,
    comptime schedule: Schedule,
) NifDef {
    return .{
        .name = name,
        .arity = @intCast(arity),
        .fptr = wrapFunction(arity, handler),
        .schedule = schedule,
    };
}

pub const LoadFn = fn (Env, Term) LoadError!void;

fn buildFuncs(comptime defs: []const NifDef) [defs.len]beam.ErlNifFunc {
    var funcs: [defs.len]beam.ErlNifFunc = undefined;
    inline for (defs, 0..) |def, index| {
        funcs[index] = .{
            .name = def.name.ptr,
            .arity = def.arity,
            .fptr = def.fptr,
            .flags = scheduleFlags(def.schedule),
        };
    }
    return funcs;
}

/// Produce the `ErlNifEntry` for a module. The entry and function table have
/// static storage owned by this instantiation.
pub fn nifInit(
    comptime module_name: [:0]const u8,
    comptime defs: []const NifDef,
    comptime load_fn: ?LoadFn,
) *Entry {
    const Lifecycle = if (load_fn) |load_handler| struct {
        fn cLoad(
            raw_env: ?*beam.ErlNifEnv,
            priv_data: [*c]?*anyopaque,
            load_info: Term,
        ) callconv(.c) c_int {
            _ = priv_data;
            const env = Env{ .raw = raw_env };
            load_handler(env, load_info) catch return 1;
            return 0;
        }
    } else struct {};

    const Storage = struct {
        var funcs = buildFuncs(defs);
        var entry: Entry = undefined;
    };

    Storage.entry = .{
        .major = beam.ERL_NIF_MAJOR_VERSION,
        .minor = beam.ERL_NIF_MINOR_VERSION,
        .name = module_name.ptr,
        .num_of_funcs = @intCast(defs.len),
        .funcs = &Storage.funcs,
        .load = if (load_fn != null) &Lifecycle.cLoad else null,
        .reload = null,
        .upgrade = null,
        .unload = null,
        .vm_variant = beam.ERL_NIF_VM_VARIANT,
        .options = 1,
        .sizeof_ErlNifResourceTypeInit = @sizeOf(beam.ErlNifResourceTypeInit),
        .min_erts = beam.ERL_NIF_MIN_ERTS_VERSION,
    };
    return &Storage.entry;
}

// ============================================================================
// Test-only link support
// ============================================================================

// Unit tests of this module link as an executable, which materializes wrapped
// handler code whose bodies reference BEAM C API symbols. In a NIF cdylib the
// VM supplies those symbols, so this module only exports no-op definitions
// while running under `zig test`. The stubs are never meaningfully called by
// the tests: every BEAM-observed behaviour is covered by the `zig_nif_probe`
// conformance library instead.
comptime {
    if (builtin.is_test) {
        @export(&testStubEnifMakeAtom, .{ .name = "enif_make_atom" });
        @export(&testStubEnifMakeLong, .{ .name = "enif_make_long" });
        @export(&testStubEnifGetLong, .{ .name = "enif_get_long" });
        @export(&testStubEnifInspectBinary, .{ .name = "enif_inspect_binary" });
        @export(&testStubEnifAllocBinary, .{ .name = "enif_alloc_binary" });
        @export(&testStubEnifMakeBinary, .{ .name = "enif_make_binary" });
        @export(&testStubEnifMakeBadarg, .{ .name = "enif_make_badarg" });
        @export(&testStubEnifRaiseException, .{ .name = "enif_raise_exception" });
        @export(&testStubEnifIsMap, .{ .name = "enif_is_map" });
        @export(&testStubEnifGetMapValue, .{ .name = "enif_get_map_value" });
        @export(&testStubEnifMutexCreate, .{ .name = "enif_mutex_create" });
        @export(&testStubEnifMutexDestroy, .{ .name = "enif_mutex_destroy" });
        @export(&testStubEnifMutexLock, .{ .name = "enif_mutex_lock" });
        @export(&testStubEnifMutexUnlock, .{ .name = "enif_mutex_unlock" });
        @export(&testStubEnifInitResourceType, .{ .name = "enif_init_resource_type" });
        @export(&testStubEnifAllocResource, .{ .name = "enif_alloc_resource" });
        @export(&testStubEnifMakeResource, .{ .name = "enif_make_resource" });
        @export(&testStubEnifReleaseResource, .{ .name = "enif_release_resource" });
        @export(&testStubEnifGetResource, .{ .name = "enif_get_resource" });
    }
}

fn testStubEnifMakeAtom(env: ?*beam.ErlNifEnv, name: [*c]const u8) callconv(.c) Term {
    _ = env;
    _ = name;
    return 0;
}

fn testStubEnifMakeLong(env: ?*beam.ErlNifEnv, value: c_long) callconv(.c) Term {
    _ = env;
    _ = value;
    return 0;
}

fn testStubEnifGetLong(env: ?*beam.ErlNifEnv, term: Term, ip: [*c]c_long) callconv(.c) c_int {
    _ = env;
    _ = term;
    _ = ip;
    return 0;
}

fn testStubEnifInspectBinary(env: ?*beam.ErlNifEnv, bin_term: Term, bin: [*c]beam.ErlNifBinary) callconv(.c) c_int {
    _ = env;
    _ = bin_term;
    _ = bin;
    return 0;
}

fn testStubEnifAllocBinary(size: usize, bin: [*c]beam.ErlNifBinary) callconv(.c) c_int {
    _ = size;
    _ = bin;
    return 0;
}

fn testStubEnifMakeBinary(env: ?*beam.ErlNifEnv, bin: [*c]beam.ErlNifBinary) callconv(.c) Term {
    _ = env;
    _ = bin;
    return 0;
}

fn testStubEnifMakeBadarg(env: ?*beam.ErlNifEnv) callconv(.c) Term {
    _ = env;
    return 0;
}

fn testStubEnifRaiseException(env: ?*beam.ErlNifEnv, reason: Term) callconv(.c) Term {
    _ = env;
    _ = reason;
    return 0;
}

fn testStubEnifIsMap(env: ?*beam.ErlNifEnv, term: Term) callconv(.c) c_int {
    _ = env;
    _ = term;
    return 0;
}

fn testStubEnifGetMapValue(env: ?*beam.ErlNifEnv, map: Term, key: Term, value: [*c]Term) callconv(.c) c_int {
    _ = env;
    _ = map;
    _ = key;
    _ = value;
    return 0;
}

fn testStubEnifMutexCreate(name: [*c]u8) callconv(.c) ?*beam.ErlNifMutex {
    _ = name;
    return null;
}

fn testStubEnifMutexDestroy(mtx: ?*beam.ErlNifMutex) callconv(.c) void {
    _ = mtx;
}

fn testStubEnifMutexLock(mtx: ?*beam.ErlNifMutex) callconv(.c) void {
    _ = mtx;
}

fn testStubEnifMutexUnlock(mtx: ?*beam.ErlNifMutex) callconv(.c) void {
    _ = mtx;
}

fn testStubEnifInitResourceType(
    env: ?*beam.ErlNifEnv,
    name_str: [*c]const u8,
    init: [*c]const beam.ErlNifResourceTypeInit,
    flags: beam.ErlNifResourceFlags,
    tried: [*c]beam.ErlNifResourceFlags,
) callconv(.c) ?*beam.ErlNifResourceType {
    _ = env;
    _ = name_str;
    _ = init;
    _ = flags;
    _ = tried;
    return null;
}

fn testStubEnifAllocResource(resource_type: ?*beam.ErlNifResourceType, size: usize) callconv(.c) ?*anyopaque {
    _ = resource_type;
    _ = size;
    return null;
}

fn testStubEnifMakeResource(env: ?*beam.ErlNifEnv, obj: ?*anyopaque) callconv(.c) Term {
    _ = env;
    _ = obj;
    return 0;
}

fn testStubEnifReleaseResource(obj: ?*anyopaque) callconv(.c) void {
    _ = obj;
}

fn testStubEnifGetResource(env: ?*beam.ErlNifEnv, term: Term, resource_type: ?*beam.ErlNifResourceType, objp: [*c]?*anyopaque) callconv(.c) c_int {
    _ = env;
    _ = term;
    _ = resource_type;
    _ = objp;
    return 0;
}

// ============================================================================
// Unit tests (pure Zig, no BEAM required)
// ============================================================================

const testing = std.testing;

fn testEchoHandler(env: Env, args: []const Term) CallError!Term {
    _ = env;
    return args[0];
}

fn testAtomHandler(env: Env, args: []const Term) CallError!Term {
    _ = args;
    return env.atom("ok");
}

/// Exhaustive switch over `CallError`: adding a variant without updating the
/// mapping used by `applyCallError` fails to compile because there is no else
/// prong.
fn callErrorHandled(err: CallError) bool {
    return switch (err) {
        error.BadArg, error.OutOfMemory => true,
    };
}

/// Exhaustive switch over `LoadError`: adding a variant forces review of the
/// load-failure path in `nifInit` (and of resource registration).
fn loadErrorHandled(err: LoadError) bool {
    return switch (err) {
        error.ManifestMismatch, error.ResourceRegistrationFailed, error.OutOfMemory => true,
    };
}

test "scheduleFlags maps Schedule values to the BEAM dirty flags" {
    try testing.expectEqual(@as(c_uint, 0), scheduleFlags(.normal));
    try testing.expectEqual(@as(c_uint, @intCast(beam.ERL_NIF_DIRTY_JOB_CPU_BOUND)), scheduleFlags(.dirty_cpu));
    try testing.expectEqual(@as(c_uint, @intCast(beam.ERL_NIF_DIRTY_JOB_IO_BOUND)), scheduleFlags(.dirty_io));
    try testing.expect(beam.ERL_NIF_DIRTY_JOB_CPU_BOUND != beam.ERL_NIF_DIRTY_JOB_IO_BOUND);
}

test "nif stores the declared name, arity, and schedule" {
    const def = comptime nif("probe_two", 2, testEchoHandler, .dirty_cpu);
    try testing.expectEqualStrings("probe_two", def.name);
    try testing.expectEqual(@as(c_uint, 2), def.arity);
    try testing.expectEqual(Schedule.dirty_cpu, def.schedule);
    // NifDef.fptr is a non-optional pointer: invoking it proves it is valid.
    var argv = [_]Term{ 7, 9 };
    try testing.expectEqual(@as(Term, 7), def.fptr(null, 2, &argv));
}

test "buildFuncs builds an ErlNifFunc table with mapped schedule flags" {
    const funcs = comptime buildFuncs(&.{
        nif("probe_add", 2, testEchoHandler, .normal),
        nif("probe_cpu", 1, testEchoHandler, .dirty_cpu),
        nif("probe_io", 1, testAtomHandler, .dirty_io),
    });
    try testing.expectEqual(@as(usize, 3), funcs.len);
    try testing.expectEqualStrings("probe_add", std.mem.span(funcs[0].name));
    try testing.expectEqual(@as(c_uint, 2), funcs[0].arity);
    try testing.expectEqual(@as(c_uint, 0), funcs[0].flags);
    try testing.expectEqual(@as(c_uint, @intCast(beam.ERL_NIF_DIRTY_JOB_CPU_BOUND)), funcs[1].flags);
    try testing.expectEqual(@as(c_uint, @intCast(beam.ERL_NIF_DIRTY_JOB_IO_BOUND)), funcs[2].flags);
    try testing.expect(funcs[0].fptr != null);
    try testing.expect(funcs[1].fptr != null);
    try testing.expect(funcs[2].fptr != null);
    try testing.expect(funcs[0].fptr.? != funcs[1].fptr.?);
    try testing.expect(funcs[0].fptr.? != funcs[2].fptr.?);
    try testing.expect(funcs[1].fptr.? != funcs[2].fptr.?);
}

test "wrapped handler dispatches to the caller with declared arity" {
    const def = comptime nif("probe_one", 1, testEchoHandler, .normal);
    var argv = [_]Term{4242};
    try testing.expectEqual(@as(Term, 4242), def.fptr(null, 1, &argv));
}

test "CallError and LoadError variants are handled exhaustively at their switch sites" {
    comptime {
        for (@typeInfo(CallError).error_set.error_names.?) |name| {
            if (!callErrorHandled(@field(CallError, name))) unreachable;
        }
        for (@typeInfo(LoadError).error_set.error_names.?) |name| {
            if (!loadErrorHandled(@field(LoadError, name))) unreachable;
        }
    }
}
