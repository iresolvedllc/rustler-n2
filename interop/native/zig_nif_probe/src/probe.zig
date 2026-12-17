//! Test-only NIF library that exercises every `zig_nif` runtime API directly
//! through the real BEAM. It is deliberately not contract-driven: there is no
//! manifest gate, and the load callback only registers the resource type, so
//! conformance tests can call each API with plain Erlang terms.
//!
//! Behaviours chosen here (and asserted by the conformance suite):
//! - decoding failures return `error.BadArg` (mapped to `badarg`);
//! - `probe_resource_get`/`add`/`close` on a term that is not a probe resource
//!   return `badarg`, including resources of other native modules;
//! - a closed resource rejects `add` with `{error, closed}` and accepts a
//!   second `close` as `ok`.

const std = @import("std");
const zig_nif = @import("zig_nif");

const Env = zig_nif.Env;
const Term = zig_nif.Term;
const CallError = zig_nif.CallError;

fn okTuple(env: Env, value: Term) Term {
    return env.tuple2(env.atom("ok"), value);
}

fn errorTuple(env: Env, comptime name: [:0]const u8) Term {
    return env.tuple2(env.atom("error"), env.atom(name));
}

fn boolAtom(env: Env, value: bool) Term {
    return if (value) env.atom("true") else env.atom("false");
}

// ---------------------------------------------------------------------------
// Probe resource
// ---------------------------------------------------------------------------

const ProbeResource = struct {
    mutex: zig_nif.Mutex,
    value: i64,
    closed: bool,
};

/// Live probe resources: incremented by `probe_resource_new` and decremented by
/// the destructor, letting tests assert the VM destroyed every resource.
var live_count = std.atomic.Value(i64).init(0);

fn destroyProbeResource(resource: *ProbeResource) void {
    resource.mutex.destroy();
    _ = live_count.fetchSub(1, .monotonic);
}

const ProbeResourceType = zig_nif.Resource(ProbeResource, destroyProbeResource);
var probe_type: ?ProbeResourceType = null;

fn probe_integer_value(env: Env, args: []const Term) CallError!Term {
    const value = try zig_nif.integerValue(env, args[0]);
    return okTuple(env, env.integer(value));
}

/// Borrow the input bytes and return an owned copy: proves `binarySlice` gives
/// a usable borrow for the duration of the call and `copyBinary` makes a new
/// BEAM-owned binary from it.
fn probe_binary_slice(env: Env, args: []const Term) CallError!Term {
    const borrowed = try zig_nif.binarySlice(env, args[0]);
    return zig_nif.copyBinary(env, borrowed);
}

/// `copyBinary` fed from Zig-owned (stack) memory instead of BEAM-borrowed
/// bytes, proving the copy path works for arbitrary memory. Larger binaries
/// fall back to the borrowed path.
const copy_scratch_len = 64 * 1024;

fn probe_copy_binary(env: Env, args: []const Term) CallError!Term {
    const borrowed = try zig_nif.binarySlice(env, args[0]);
    if (borrowed.len <= copy_scratch_len) {
        var scratch: [copy_scratch_len]u8 = undefined;
        @memcpy(scratch[0..borrowed.len], borrowed);
        return zig_nif.copyBinary(env, scratch[0..borrowed.len]);
    }
    return zig_nif.copyBinary(env, borrowed);
}

fn probe_resource_new(env: Env, args: []const Term) CallError!Term {
    const initial = try zig_nif.integerValue(env, args[0]);
    const resource = probe_type orelse return error.BadArg;
    const mutex = try zig_nif.Mutex.create("zig_nif_probe_resource");
    const term = resource.create(env, .{
        .mutex = mutex,
        .value = initial,
        .closed = false,
    }) catch |err| {
        mutex.destroy();
        return err;
    };
    _ = live_count.fetchAdd(1, .monotonic);
    return term;
}

fn probe_resource_get(env: Env, args: []const Term) CallError!Term {
    const resource = probe_type orelse return error.BadArg;
    const probe = resource.get(env, args[0]) orelse return error.BadArg;

    var guard = probe.mutex.lock();
    defer guard.unlock();

    return okTuple(env, env.integer(probe.value));
}

fn probe_resource_add(env: Env, args: []const Term) CallError!Term {
    const delta = try zig_nif.integerValue(env, args[1]);
    const resource = probe_type orelse return error.BadArg;
    const probe = resource.get(env, args[0]) orelse return error.BadArg;

    var guard = probe.mutex.lock();
    defer guard.unlock();

    if (probe.closed) return errorTuple(env, "closed");
    probe.value = std.math.add(i64, probe.value, delta) catch return error.BadArg;
    return okTuple(env, env.integer(probe.value));
}

fn probe_resource_close(env: Env, args: []const Term) CallError!Term {
    const resource = probe_type orelse return error.BadArg;
    const probe = resource.get(env, args[0]) orelse return error.BadArg;

    var guard = probe.mutex.lock();
    defer guard.unlock();

    if (probe.closed) return env.atom("ok");
    probe.closed = true;
    return okTuple(env, env.integer(probe.value));
}

fn probe_resource_live_count(env: Env, args: []const Term) CallError!Term {
    _ = args;
    return env.integer(live_count.load(.monotonic));
}

// ---------------------------------------------------------------------------
// Term construction and map lookups
// ---------------------------------------------------------------------------

/// Builds `{test, 42, {a, b}}` through `Env.atom`, `Env.integer`, and
/// `Env.tuple2`/`Env.tuple3`.
fn probe_make_terms(env: Env, args: []const Term) CallError!Term {
    _ = args;
    const inner = env.tuple2(env.atom("a"), env.atom("b"));
    return env.tuple3(env.atom("test"), env.integer(42), inner);
}

/// Map lookups with a runtime key term (see the runtime-key variants added to
/// zig_nif alongside the comptime manifest helpers). Keys may be any term.
fn probe_map_binary_equals(env: Env, args: []const Term) CallError!Term {
    const expected = try zig_nif.binarySlice(env, args[2]);
    return boolAtom(env, zig_nif.mapBinaryEqualsKey(env, args[0], args[1], expected));
}

fn probe_map_int_equals(env: Env, args: []const Term) CallError!Term {
    const expected = try zig_nif.integerValue(env, args[2]);
    return boolAtom(env, zig_nif.mapIntEqualsKey(env, args[0], args[1], expected));
}

// ---------------------------------------------------------------------------
// Dirty scheduling
// ---------------------------------------------------------------------------

fn sleepMillis(milliseconds: u64) void {
    var request = std.c.timespec{
        .sec = @intCast(milliseconds / 1000),
        .nsec = @intCast((milliseconds % 1000) * std.time.ns_per_ms),
    };
    var remaining = request;
    var attempts: u8 = 0;
    while (attempts < 8) : (attempts += 1) {
        if (std.c.nanosleep(&request, &remaining) == 0) return;
        if (remaining.sec == 0 and remaining.nsec == 0) return;
        request = remaining;
    }
}

/// Dirty-IO scheduled smoke probe: sleeps then returns `ok`, proving dirty_io
/// flags work end-to-end.
fn probe_sleep_dirty(env: Env, args: []const Term) CallError!Term {
    const milliseconds = try zig_nif.integerValue(env, args[0]);
    if (milliseconds < 0) return errorTuple(env, "invalid_duration");
    sleepMillis(@intCast(milliseconds));
    return env.atom("ok");
}

// ---------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------

fn load(env: Env, load_info: Term) zig_nif.LoadError!void {
    _ = load_info;
    // No manifest gate: the probe is not contract-driven. Registration
    // failures propagate as LoadError, which fails the NIF load as designed.
    probe_type = try ProbeResourceType.open(env, "zig_nif_probe_resource");
}

const nifs = [_]zig_nif.NifDef{
    zig_nif.nif("probe_integer_value", 1, probe_integer_value, .normal),
    zig_nif.nif("probe_binary_slice", 1, probe_binary_slice, .normal),
    zig_nif.nif("probe_copy_binary", 1, probe_copy_binary, .normal),
    zig_nif.nif("probe_resource_new", 1, probe_resource_new, .normal),
    zig_nif.nif("probe_resource_get", 1, probe_resource_get, .normal),
    zig_nif.nif("probe_resource_add", 2, probe_resource_add, .normal),
    zig_nif.nif("probe_resource_close", 1, probe_resource_close, .normal),
    zig_nif.nif("probe_resource_live_count", 0, probe_resource_live_count, .normal),
    zig_nif.nif("probe_make_terms", 0, probe_make_terms, .normal),
    zig_nif.nif("probe_map_binary_equals", 3, probe_map_binary_equals, .normal),
    zig_nif.nif("probe_map_int_equals", 3, probe_map_int_equals, .normal),
    zig_nif.nif("probe_sleep_dirty", 1, probe_sleep_dirty, .dirty_io),
};

export fn nif_init() callconv(.c) *zig_nif.Entry {
    return zig_nif.nifInit("zig_nif_probe", &nifs, load);
}
