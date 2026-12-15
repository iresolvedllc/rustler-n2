#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
build="$root/interop/conformance/erlang/_scheduler_build"
rm -rf "$build"
mkdir -p "$build"

erlc -o "$build" \
  "$root"/interop/generated/walking_skeleton/rust/erlang/walking_skeleton_rust_nif.erl \
  "$root"/interop/generated/walking_skeleton/rust/erlang/walking_skeleton_rust.erl \
  "$root"/interop/generated/walking_skeleton/zig/erlang/walking_skeleton_zig_nif.erl \
  "$root"/interop/generated/walking_skeleton/zig/erlang/walking_skeleton_zig.erl \
  "$root"/interop/conformance/erlang/walking_skeleton_scheduler_tests.erl

export WALKING_SKELETON_RUST_PATH="${WALKING_SKELETON_RUST_PATH:-$root/target/debug/libwalking_skeleton_rust_nif}"
export WALKING_SKELETON_ZIG_PATH="${WALKING_SKELETON_ZIG_PATH:-$root/interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif}"

erl +S 1:1 +SDio 1 -noshell -pa "$build" -eval '
Rust = os:getenv("WALKING_SKELETON_RUST_PATH"),
Zig = os:getenv("WALKING_SKELETON_ZIG_PATH"),
ok = walking_skeleton_rust_nif:load(Rust),
ok = walking_skeleton_zig_nif:load(Zig),
Result = eunit:test(walking_skeleton_scheduler_tests, [verbose]),
io:format("Scheduler validation result: ~p~n", [Result]),
halt(case Result of ok -> 0; _ -> 1 end).'
