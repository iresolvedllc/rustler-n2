#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
project="$root/interop/conformance/elixir"

rm -rf "$project/test/generated"
mkdir -p "$project/test/generated"
cp "$root"/interop/generated/walking_skeleton/rust/elixir_test/*.exs \
  "$root"/interop/generated/walking_skeleton/zig/elixir_test/*.exs \
  "$project/test/generated/"

export WALKING_SKELETON_RUST_PATH="${WALKING_SKELETON_RUST_PATH:-$root/target/debug/libwalking_skeleton_rust_nif}"
export WALKING_SKELETON_ZIG_PATH="${WALKING_SKELETON_ZIG_PATH:-$root/interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif}"

cd "$project"
mix test "$@"
