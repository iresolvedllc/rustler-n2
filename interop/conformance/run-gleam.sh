#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
project="$root/interop/conformance/gleam"

mkdir -p "$project/src" "$project/test"
rm -f \
  "$project"/src/walking_skeleton_*.gleam \
  "$project"/src/walking_skeleton_*_nif.erl \
  "$project"/src/nif_interop.gleam \
  "$project"/src/nif_interop_gleam_ffi.erl \
  "$project"/test/walking_skeleton_*_conformance_test.gleam

cp "$root"/interop/runtime/gleam/nif_interop.gleam "$project/src/"
cp "$root"/interop/runtime/gleam/nif_interop_gleam_ffi.erl "$project/src/"

for backend in rust zig; do
  cp "$root/interop/generated/walking_skeleton/$backend/gleam/walking_skeleton_${backend}.gleam" "$project/src/"
  cp "$root/interop/generated/walking_skeleton/$backend/gleam/walking_skeleton_${backend}_nif.erl" "$project/src/"
  cp "$root/interop/generated/walking_skeleton/$backend/gleam/walking_skeleton_${backend}_conformance_test.gleam" "$project/test/"
done

export WALKING_SKELETON_RUST_PATH="${WALKING_SKELETON_RUST_PATH:-$root/target/debug/libwalking_skeleton_rust_nif}"
export WALKING_SKELETON_ZIG_PATH="${WALKING_SKELETON_ZIG_PATH:-$root/interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif}"

cd "$project"
gleam deps download
gleam test "$@"
