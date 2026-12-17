#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
build="$root/interop/conformance/erlang/_zig_surface_build"
rm -rf "$build"
mkdir -p "$build"

erlc -o "$build" \
  "$root"/interop/generated/walking_skeleton/zig/erlang/walking_skeleton_zig_nif.erl \
  "$root"/interop/generated/walking_skeleton/zig/erlang/walking_skeleton_zig.erl \
  "$root"/interop/native/zig_nif_probe/erlang/zig_nif_probe.erl \
  "$root"/interop/conformance/erlang/zig_surface_tests.erl

export ZIG_NIF_PROBE_PATH="${ZIG_NIF_PROBE_PATH:-$root/interop/native/zig_nif_probe/zig-out/lib/libzig_nif_probe}"
export WALKING_SKELETON_ZIG_PATH="${WALKING_SKELETON_ZIG_PATH:-$root/interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif}"

if [[ ! -f "${WALKING_SKELETON_ZIG_PATH}.so" ]]; then
  echo "warning: walking_skeleton_zig NIF not built; run" >&2
  echo "  (cd interop/native/walking_skeleton_zig && zig build)" >&2
  echo "to enable the cross-module resource-isolation test." >&2
fi

eval_script='
Probe = os:getenv("ZIG_NIF_PROBE_PATH"),
ZigSkeleton = os:getenv("WALKING_SKELETON_ZIG_PATH"),
ok = zig_nif_probe:load(Probe),
ok = walking_skeleton_zig_nif:load(ZigSkeleton),
Result = eunit:test(zig_surface_tests, [verbose]),
io:format("Zig surface result (~s): ~p~n",
          [os:getenv("ZIG_SURFACE_PASS_LABEL", "?"), Result]),
halt(case Result of ok -> 0; _ -> 1 end).'

# Pass 1: single normal scheduler, so the dirty-IO probe must not block the
# only normal scheduler while timer messages still arrive.
export ZIG_SURFACE_PASS_LABEL="single scheduler"
erl +S 1:1 +SDio 1 -noshell -pa "$build" -eval "$eval_script"

# Pass 2: default scheduler count, so the mutex stress test gets real
# parallelism. The dirty-IO test relaxes its check in this configuration.
export ZIG_SURFACE_PASS_LABEL="parallel schedulers"
erl -noshell -pa "$build" -eval "$eval_script"
