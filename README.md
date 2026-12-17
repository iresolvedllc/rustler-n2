# Rustler N2

[![NIF interop](https://github.com/iresolvedllc/rustler-n2/actions/workflows/interop.yml/badge.svg)](https://github.com/iresolvedllc/rustler-n2/actions/workflows/interop.yml)
[![Last Updated](https://img.shields.io/github/last-commit/iresolvedllc/rustler-n2.svg)](https://github.com/iresolvedllc/rustler-n2/commits/master)

Rustler N2 is a GitHub-only variant of [Rustler](https://github.com/rusterlium/rustler) for writing BEAM Native Implemented Functions (NIFs). Its goal is full, first-class support for:

**Native backends:** Rust and Zig  
**BEAM frontends:** Erlang, Gleam, and Elixir

Rust's safety guarantees and Rustler's ergonomics remain central, but Rust is no longer the only native backend. Rust and Zig are peer implementations behind one contract-driven interop layer, and every NIF is validated against the same shared conformance corpus through Erlang, Elixir, and Gleam wrappers.

Rustler N2 is **not published to Hex.pm or crates.io**. It is distributed only from this GitHub repository, so consume it as a Git dependency (see [Getting started](#getting-started)).

## What the N2 variant adds

- **Contract-driven NIF generation** — a language-neutral JSON contract and case corpus describe functions, types, resources, and scheduling. `nifgen` validates them and emits backend- and frontend-specific glue for Rust, Zig, Erlang, Elixir, and Gleam.
- **Zig as a peer backend** — the `interop/native/zig_nif` runtime is a standalone NIF surface that does not link Rust, Rustler, or any generated Rust code. It hides `erl_nif.h` behind a checked Zig API with fallible decoding, owned-copy binary output, guarded locks, typed resource destructors, and generated NIF entry tables.
- **Three supported frontends** — generated Erlang modules, Elixir modules, and Gleam wrappers share the same contract semantics. Every wrapper delegates validation to the generated native entry point, so bypassing the wrapper does not bypass checks.
- **Validated NIF loads** — generated modules pass a load manifest to the native load callback. The manifest records contract name, version, hash, schema version, adapter ABI version, backend, and raw module. A mismatched manifest rejects the load before any resource types are registered, leaves the module unloaded, and can be retried with a valid manifest. Rustler's `rustler::init!` accepts a `validate = function` hook for this pre-registration check.
- **Scheduling classes in the contract** — functions declare `normal`, `dirty_cpu`, or `dirty_io`. Generated Zig adapters place the flags directly in the NIF table; Rust load-time validation compares the contract's expected names, arities, and scheduler flags with the compiled `#[rustler::nif]` registrations.
- **Shared conformance testing** — one conformance corpus drives both backends through EUnit (Erlang), ExUnit (Elixir), and Gleeunit (Gleam), covering arithmetic boundaries, malformed raw calls, multi-step resource lifecycle scripts, concurrency, GC stress, cross-module resource isolation, load rejection and retry, and dirty-scheduler responsiveness.

## Current status

The interop layer is an executable walking skeleton, not yet a production guarantee. Today it proves the full pipeline end to end:

- Contract functions over `i64`, `binary`, `unit`, owned resources, and closed-set `{ok, Value} | {error, Reason}` results.
- Concurrent resource methods, explicit close, destructor-on-GC, and rejection of handles from other native modules.
- Generated Erlang, Elixir, and Gleam wrappers plus tests, checked for staleness in CI.
- Load-manifest validation and dirty-I/O scheduler responsiveness tested across both backends and all three frontends.
- CI coverage on OTP 27 and 29, Elixir 1.18, Gleam 1.19, Rust stable, and Zig 0.17.1 in Debug, ReleaseSafe, and ReleaseFast modes.

See [`interop/README.md`](interop/README.md) for the detailed design, contract subset, test matrix, and the ordered list of remaining reliability work before full support is claimed.

## What it looks like

A regular Rust NIF still looks like a Rustler NIF:

```rust
#[rustler::nif]
fn add(a: i64, b: i64) -> i64 {
    a + b
}

rustler::init!("Elixir.Math");
```

Contract-backed NIFs additionally get generated wrappers for every frontend and a manifest check at load time. Given a contract function such as `add(i64, i64) -> i64`, `nifgen` emits the Rust manifest glue, the Zig adapter and NIF table, and the Erlang, Elixir, and Gleam modules and tests. The Rust and Zig implementations provide the handler bodies; the generated code stays in sync with the contract.

## Getting started

Rustler N2 is consumed directly from GitHub.

For an Elixir project, depend on the Mix package from this repository:

```elixir
defp deps do
  [
    {:rustler, github: "iresolvedllc/rustler-n2", sparse: "rustler_mix"}
  ]
end
```

For a NIF crate, depend on `rustler` from this repository:

```toml
[dependencies]
rustler = { git = "https://github.com/iresolvedllc/rustler-n2" }
```

To explore the Rust/Zig interop layer and its generated Erlang, Elixir, and Gleam wrappers, run the conformance suite from the repository root:

```sh
just interop-generate          # regenerate wrappers and conformance tests
just interop-check-generated   # verify generated files are current
just interop-build             # build the Rust cdylib and Zig ReleaseSafe cdylib
just interop-test              # generated checks, builds, Zig unit tests, all frontends
```

### Requirements for the interop layer

- Erlang/OTP 27 or newer (`nifgen` uses OTP's `json` module) and `erl_nif.h` from the active Erlang installation
- Elixir 1.18 and Gleam 1.19 for the Mix and Gleam conformance projects
- Rust stable (MSRV 1.91) and Zig 0.17.1
- [`just`](https://github.com/casey/just) for the repository recipes

Per-frontend commands and native artifact overrides are documented in [`interop/README.md`](interop/README.md#commands).

### Supported Rustler features and NIF versions

The core `rustler` crate retains upstream Rustler's API and feature set, including derive-based term encoding/decoding, resource objects, `serde` support, big integers, and panic catching before unwinding into C.

- **MSRV:** Rust 1.91
- **OTP/Elixir:** aims to support the newest three major OTP versions and newest three minor Elixir versions
- **NIF version:** defaults to `2.17` (Erlang/OTP 26). Enable `nif_version_2_18` for Erlang/OTP 29 features, or disable default features and select an older version explicitly:

```toml
[dependencies]
rustler = { git = "https://github.com/iresolvedllc/rustler-n2", default-features = false, features = ["nif_version_2_15"] }
```

## Repository layout

```text
rustler/             Rustler core library and OTP headers
rustler_codegen/    procedural macros for Rustler
rustler_mix/         Mix compiler and project generator
rustler_tests/       Rustler language and runtime tests
rustler_benchmarks/  Rustler benchmarks
interop/             contract-driven Rust/Zig <-> Erlang/Elixir/Gleam interop
```

## License and attribution

Rustler N2 is a fork of [Rustler](https://github.com/rusterlium/rustler), originally created by Hansihe and the Rustler contributors, and is maintained by [iResolved, LLC](https://github.com/iresolvedllc).

Licensed under either of

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE) or http://www.apache.org/licenses/LICENSE-2.0)
- MIT license ([LICENSE-MIT](LICENSE-MIT) or http://opensource.org/licenses/MIT)

at your option.

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion in the work by you, as defined in the Apache-2.0 license, shall be dual licensed as above, without any additional terms or conditions.
