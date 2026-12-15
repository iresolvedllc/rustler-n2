# Rustler interop

This directory is the first executable slice of the language-neutral NIF work. It proves one contract can drive a Rust NIF and an independent Zig NIF, with generated wrappers and conformance tests in Erlang, Elixir, and Gleam.

The Zig implementation does not link Rust, the Rustler runtime, or any Rust-generated code. Rust and Zig are peer native backends. Each contract call is tested through the public wrapper in every frontend and, for malformed input, through the raw NIF entry point.

## What runs today

- `contracts/walking_skeleton.json` describes scalar functions, binary echo, a concurrent `counter` resource, and a `dirty_io` sleeping function.
- `contracts/walking_skeleton.cases.json` is the shared conformance corpus. It contains valid calls, arithmetic boundary values, malformed raw calls, and multi-step resource scripts.
- `tools/nifgen` validates the contract and corpus, then emits deterministic backend-specific files under `generated/`. A `check` mode fails when generated files are missing, stale, or extra.
- `native/walking_skeleton_rust` implements the contract with Rustler.
- `native/walking_skeleton_zig` implements it with Zig through the `native/zig_nif` runtime. It has no Rust dependency.
- `native/zig_nif` is the first Zig NIF runtime surface. The NIF implementation imports only this module and never calls the BEAM C API directly.
- Generated Erlang, Elixir, and Gleam wrappers expose typed signatures and opaque resource types. Every wrapper delegates validation to the generated native entry point; a caller that bypasses the wrapper reaches the same checks.
- The Gleam runtime inspects native results on the Erlang side and returns scalar Gleam values. Generated Gleam code does not assume the Erlang representation of custom Gleam types.

Generated modules pass a load manifest to the native load callback. The generated native manifest files compile the contract name, version, contract hash, schema version, adapter ABI version, backend, and raw module into the artifact and provide a `matches` function for those fields. Both native backends call that generated check before resource-type registration; a rejected load leaves the module unloaded, its NIF functions unavailable, and the same module can still be loaded later with a valid manifest. Failures emit a native diagnostic on stderr as well as returning an error from `erlang:load_nif/2`.

The Zig runtime hides `erl_nif.h` from NIF code. Handlers receive an `Env` and a slice containing exactly their declared arguments. Integer and binary decoding return `CallError` values instead of relying on failed C predicate calls, binary output goes through an owned-copy helper, exceptions and `badarg` mapping happen in the generated adapter, and resource types carry a destructor that receives only a pointer to the resource value. Locks use a guard type, scheduling is part of each NIF definition, and function definitions are wrapped into a checked C entry table by the runtime.

For Zig, `nifgen` now emits `native/adapter.zig` as well. It owns the exported `nif_init`, the `ErlNifFunc` table generated from contract names and arities, and the load gate that runs the generated manifest check before calling the implementation's resource-loading function. `src/implementation.zig` contains only contract handlers and a load hook; it has no function table, export macro, or manifest comparison code to keep in sync by hand.

Rustler's `rustler::init!` now accepts `validate = function` for this pre-registration check, alongside the existing `load = function` callback. This is a small core addition to Rustler so Rust NIFs do not have to validate only after resources are already registered.

## Commands

From the repository root:

```sh
just interop-generate          # regenerate wrappers and conformance tests
just interop-check-generated   # verify generated files are current
just interop-build             # Rust cdylib + Zig ReleaseSafe cdylib
just interop-test              # generated checks, builds, unit tests, all frontends
```

Run one frontend after building both native libraries:

```sh
./interop/conformance/run-erlang.sh
./interop/conformance/run-elixir.sh
./interop/conformance/run-gleam.sh
./interop/conformance/run-load-validation.sh
./interop/conformance/run-scheduler-validation.sh
```

Native artifact paths default to:

- Rust: `target/debug/libwalking_skeleton_rust_nif`
- Zig: `interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif`

Set `WALKING_SKELETON_RUST_PATH` or `WALKING_SKELETON_ZIG_PATH` to override them. Paths have no platform library suffix because `erlang:load_nif/2` appends it.

Zig unit tests and conformance can be run in every build mode:

```sh
cd interop/native/walking_skeleton_zig
zig build test -Doptimize=Debug
zig build test -Doptimize=ReleaseSafe
zig build test -Doptimize=ReleaseFast
```

## Layout

```text
interop/
  contracts/                  contract and shared conformance corpus
  tools/nifgen                contract validator and code generator (Erlang escript)
  native/walking_skeleton_rust
  native/walking_skeleton_zig
  native/zig_nif/           Zig NIF runtime surface (only module importing erl_nif.h)
  runtime/gleam/              typed Gleam runtime and its Erlang support module
  generated/walking_skeleton/{rust,zig}/
    manifest.json
    native/                   generated manifest checks; Zig adapter/NIF table
    erlang/                   native module stub + public wrapper
    erlang_test/              generated EUnit cases
    elixir/                   generated Elixir wrapper
    elixir_test/              generated ExUnit cases
    gleam/                    generated Gleam wrapper, tests, and native module stub
  conformance/
    erlang/                   concurrency, GC, isolation, arity, load and scheduler tests
    elixir/                   Mix project, generated cases, runtime tests
    gleam/                    Gleam project, generated cases, runtime tests
```

`nifgen` requires OTP 27 or newer for the `json` module. Zig requires the `erl_nif.h` from the active Erlang installation; its build script asks `erl` for the include directory by default. Pass `-Dnif-include-dir=...` to `zig build` to override it.

## Current contract subset

Contract types:

- `i64`: checked signed 64-bit integer; out-of-range or non-integer inputs are `badarg`.
- `binary`: a BEAM binary, not an iolist.
- `unit`: the atom `ok`.
- `{"resource": "name"}`: a resource owned by the implementing native module.
- `{"result": {"ok": type, "error": ["atom", ...]}}`: `{ok, Value}` or `{error, Reason}` with a closed set of domain errors.

Functions may declare `"schedule": "normal"`, `"dirty_cpu"`, or `"dirty_io"`. The default is `normal`. The generated Zig adapter places the declared scheduler flags directly into its NIF table. The generated Rust manifest records the expected name, arity, and scheduler flags for every contract function; Rust's load-time validation compares those expectations with the actual registrations produced by `#[rustler::nif]`, so a missing or disagreeing macro schedule rejects the artifact before it becomes callable. `sleep_ms` is declared `dirty_io`, rejects negative durations with `{error, invalid_duration}`, sleeps for the requested milliseconds, and returns `{ok, Milliseconds}` without blocking a normal scheduler.

A native method that returns a resource creates an opaque handle. Closing marks the handle closed under the resource lock; later operations return `{error, closed}`. Resources from separate native modules are distinct types and cannot be passed to each other's methods. Both implementations use checked arithmetic and retain the previous value when addition overflows.

The generator rejects unknown schema fields used as types, duplicate definitions, reserved names, malformed cases, and invalid expectations. It is deliberately small so type and lifecycle additions must be implemented in both native backends and covered by the shared corpus before the schema grows.

## Test coverage in this slice

The shared corpus is compiled into each frontend's native test framework. The same 28 cases run against both backends through Erlang/EUnit, Elixir/ExUnit, and Gleam/Gleeunit. Cases marked `raw` bypass the wrapper and exercise native validation directly.

Handwritten runtime tests in each frontend add:

- concurrent increments checked for exact totals and linearizable results;
- `counter_close` racing with concurrent increments, with every call required to return either a valid value or `{error, closed}`;
- handles used from another process;
- sliced subbinaries and one-mebibyte binaries across forced garbage collection;
- thousands of abandoned and closed resources across garbage collection;
- wrong raw arity and cross-module resource rejection;
- Zig `checkedAdd` unit tests and all SDK-backed NIF behavior in Debug, ReleaseSafe, and ReleaseFast.

Load validation runs in fresh VMs so a rejected load can be retried. For each backend it tries eleven invalid manifests: wrong contract, version, hash, schema, ABI, backend, and raw module; a missing field; a wrong-typed field; a non-map map wrapper; and an atom instead of a map. After every rejection it proves the module's NIF functions are still unavailable, then loads the valid artifact in the same VM and calls it successfully. The script also requires the native mismatch diagnostic on stderr.

Scheduler validation starts a VM with `+S 1:1 +SDio 1`, leaving one normal scheduler and one dirty-I/O scheduler. While `sleep_ms(300)` runs, a 30 ms timer must fire and deliver its message at least 100 ms before the sleep completes. If the sleeping NIF occupies the normal scheduler, the timer and sleeper messages cannot be handled until the sleep is over, so the test fails with `normal_scheduler_blocked`. The check was also exercised against a deliberately mis-scheduled Zig NIF to confirm that it detects the failure, and a Rust NIF with a schedule annotation disagreeing with the contract is rejected at load.

The current conformance matrix covers both backends and all three frontends locally on Linux with OTP 29, Elixir 1.18, Gleam 1.19, Rust stable, and Zig 0.17.1. CI adds OTP 27 and all three Zig optimization profiles. The support matrix will only expand when a combination runs there.

## Next reliability work

This slice intentionally stops before claiming production guarantees. The next work items, in order:

1. Add a `dirty_cpu` fixture and validation that distinguishes CPU-bound from I/O-bound capacity, rather than only proving that work leaves the normal scheduler. Extend Rust validation diagnostics to identify the exact mismatched function and field.
2. Harden the Zig runtime with allocation-failure tests for every allocating helper, explicit unload/upgrade lifecycle hooks, and a second resource with a more demanding finalizer and monitor/down behavior.
3. Add asynchronous jobs with cancellation, process-death, and completion-after-crash tests.
4. Move the remaining Rust NIF registrations onto generated contract glue where practical while preserving `#[rustler::nif]` compatibility.
5. Add compile-fail and type-checking suites for each frontend, fuzzing for codecs and raw entry points, and upgrade/unload tests with live resources.
