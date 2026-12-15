#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
build="$root/interop/conformance/erlang/_build"
rm -rf "$build"
mkdir -p "$build"

erlc -o "$build" \
  "$root"/interop/generated/walking_skeleton/rust/erlang/*.erl \
  "$root"/interop/generated/walking_skeleton/zig/erlang/*.erl \
  "$root"/interop/generated/walking_skeleton/rust/erlang_test/*.erl \
  "$root"/interop/generated/walking_skeleton/zig/erlang_test/*.erl \
  "$root"/interop/conformance/erlang/*.erl

export WALKING_SKELETON_RUST_PATH="${WALKING_SKELETON_RUST_PATH:-$root/target/debug/libwalking_skeleton_rust_nif}"
export WALKING_SKELETON_ZIG_PATH="${WALKING_SKELETON_ZIG_PATH:-$root/interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif}"

erl -noshell -pa "$build" -eval '
Rust = os:getenv("WALKING_SKELETON_RUST_PATH"),
Zig = os:getenv("WALKING_SKELETON_ZIG_PATH"),
ok = walking_skeleton_rust_nif:load(Rust),
ok = walking_skeleton_zig_nif:load(Zig),
Modules = [
    walking_skeleton_rust_conformance_tests,
    walking_skeleton_zig_conformance_tests,
    walking_skeleton_runtime_tests
],
Result = eunit:test(Modules, [verbose]),
io:format("EUnit result: ~p~n", [Result]),
halt(case Result of ok -> 0; _ -> 1 end).'
