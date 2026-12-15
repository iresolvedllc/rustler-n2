const std = @import("std");
const zig_nif = @import("zig_nif");
const logic = @import("logic.zig");

const Env = zig_nif.Env;
const Term = zig_nif.Term;

const Counter = struct {
    mutex: zig_nif.Mutex,
    value: i64,
    closed: bool,
};

fn destroyCounter(counter: *Counter) void {
    counter.mutex.destroy();
}

const CounterResource = zig_nif.Resource(Counter, destroyCounter);
var counter_type: ?CounterResource = null;

fn okTuple(env: Env, value: Term) Term {
    return env.tuple2(env.atom("ok"), value);
}

fn errorTuple(env: Env, comptime name: [:0]const u8) Term {
    return env.tuple2(env.atom("error"), env.atom(name));
}

pub fn add(env: Env, args: []const Term) zig_nif.CallError!Term {
    const a = try zig_nif.integerValue(env, args[0]);
    const b = try zig_nif.integerValue(env, args[1]);
    return switch (logic.checkedAdd(a, b)) {
        .value => |sum| okTuple(env, env.integer(sum)),
        .overflow => errorTuple(env, "overflow"),
    };
}

pub fn echo_binary(env: Env, args: []const Term) zig_nif.CallError!Term {
    const input = try zig_nif.binarySlice(env, args[0]);
    return zig_nif.copyBinary(env, input);
}

pub fn counter_new(env: Env, args: []const Term) zig_nif.CallError!Term {
    const initial = try zig_nif.integerValue(env, args[0]);
    const resource = counter_type orelse return error.OutOfMemory;
    const mutex = try zig_nif.Mutex.create("walking_skeleton_counter");
    return resource.create(env, .{
        .mutex = mutex,
        .value = initial,
        .closed = false,
    }) catch |err| {
        mutex.destroy();
        return err;
    };
}

pub fn counter_add(env: Env, args: []const Term) zig_nif.CallError!Term {
    const delta = try zig_nif.integerValue(env, args[1]);
    const resource = counter_type orelse return error.BadArg;
    const counter = resource.get(env, args[0]) orelse return error.BadArg;

    var guard = counter.mutex.lock();
    defer guard.unlock();

    if (counter.closed) return errorTuple(env, "closed");
    switch (logic.checkedAdd(counter.value, delta)) {
        .overflow => return errorTuple(env, "overflow"),
        .value => |next| {
            counter.value = next;
            return okTuple(env, env.integer(next));
        },
    }
}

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

pub fn sleep_ms(env: Env, args: []const Term) zig_nif.CallError!Term {
    const milliseconds = try zig_nif.integerValue(env, args[0]);
    if (milliseconds < 0) return errorTuple(env, "invalid_duration");
    sleepMillis(@intCast(milliseconds));
    return okTuple(env, env.integer(milliseconds));
}

pub fn counter_close(env: Env, args: []const Term) zig_nif.CallError!Term {
    const resource = counter_type orelse return error.BadArg;
    const counter = resource.get(env, args[0]) orelse return error.BadArg;

    var guard = counter.mutex.lock();
    defer guard.unlock();

    counter.closed = true;
    return env.atom("ok");
}

/// Runs after the generated adapter has validated the load manifest.
pub fn load(env: Env) zig_nif.LoadError!void {
    counter_type = try CounterResource.open(env, "walking_skeleton_counter");
}
