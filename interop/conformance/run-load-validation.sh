#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
build="$root/interop/conformance/erlang/_load_validation_build"
log="$build/load-validation.log"
rm -rf "$build"
mkdir -p "$build"

erlc -o "$build" \
  "$root"/interop/generated/walking_skeleton/rust/erlang/walking_skeleton_rust_nif.erl \
  "$root"/interop/generated/walking_skeleton/zig/erlang/walking_skeleton_zig_nif.erl \
  "$root"/interop/conformance/erlang/walking_skeleton_load_validation_tests.erl

export WALKING_SKELETON_RUST_PATH="${WALKING_SKELETON_RUST_PATH:-$root/target/debug/libwalking_skeleton_rust_nif}"
export WALKING_SKELETON_ZIG_PATH="${WALKING_SKELETON_ZIG_PATH:-$root/interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif}"

set +e
erl -noshell -pa "$build" -eval '
R = eunit:test(walking_skeleton_load_validation_tests, [verbose]),
io:format("Load validation result: ~p~n", [R]),
halt(case R of ok -> 0; _ -> 1 end).' > "$log" 2>&1
status=$?
set -e

cat "$log"

if [ "$status" -ne 0 ]; then
  exit "$status"
fi

if ! grep -q "contract/ABI manifest mismatch" "$log"; then
  echo "native load callbacks did not emit a manifest mismatch diagnostic" >&2
  exit 1
fi
