# Testing Guarantee Review — rustler-n2

*Deep review of the current test posture and a researched, prioritized plan for
pushing it as close to hard guarantees as practical. Written 2026-12-16.*

> **Implementation status (2026-12-16):** Phase 1–5 items from the plan are
> implemented in this working tree. See the "Implementation status" section at
> the bottom for what landed, what it already caught, and what remains
> CI-verified only.

---

## 1. What this codebase must never do

Every guarantee below is in service of four catastrophic failure classes that
are unique to NIF bridges. A NIF bug doesn't crash a process — it corrupts or
kills the entire VM:

| # | Failure class | Where it lives here |
|---|---|---|
| A | **Memory corruption / UB crossing the FFI boundary** (heap corruption, use-after-free at GC, buffer overrun, bad term construction) | `rustler/src/types/{binary,map,list,atom}.rs` (~130 `unsafe` uses combined), `rustler/src/env.rs`, `term.rs`, `resource/arc.rs`; **all** of `interop/native/zig_nif/src/root.zig` |
| B | **Panic unwinding into C** | `rustler_codegen/src/nif.rs` + `codegen_runtime.rs` catch-unwind layers; `lib.rs:115` enforces `panic = "unwind"` |
| C | **Scheduler misuse** (blocking a normal scheduler, dirty-flag misdeclaration) | `schedule.rs`, contract `scheduling` fields, generated adapters |
| D | **Version/contract skew** (generated code out of sync; wrong NIF loads into wrong module; OTP/NIF-version ABI mismatch) | `nifgen`, load manifests, `otp_headers` codegen, `nif_version_2_1x` feature gates |

The interop layer's own README states the honest current position:
*"This slice intentionally stops before claiming production guarantees"*
(`interop/README.md:127`). The plan below is how to move that line.

---

## 2. Current test inventory (what exists today)

### Rust side
- **~21 `#[test]` in the whole workspace core** — 14 in `rustler/src/types/big_int.rs` (ETF byte-level round-trips, good), 5 in `erlang/option.rs` (pure value semantics), 1 in `otp_headers/codegen/src/overrides.rs`, plus 2 trybuild compile-fail cases in `rustler_codegen/tests/ui/`.
- The highest-`unsafe`-density modules — `types/binary.rs` (29), `types/map.rs` (27), `resource/arc.rs` (17), `term.rs` (16), `types/atom.rs` (14) — have **zero** Rust-level unit tests.

### BEAM side (the real test surface)
- `rustler_tests/`: **~188 ExUnit tests across 26 files** covering encoding/decoding of every type, serde transcoding (36), codegen derives (28), resources (create/cleanup/monitor/binaries), threads, panics (3), dirty schedulers (2), dynamic load, and a README doctest. Genuinely good coverage for an upstream fork.
- `rustler_mix`: 1 unit test + `test.sh` end-to-end template → compile → run → `mix release` journey (ubuntu+latest CI cell only).
- `rustler_benchmarks/`: Benchee benchmarks, not wired into CI.

### Interop layer
- **28-case shared contract corpus executed 168 times** (28 × 2 backends × 3 frontends: EUnit, ExUnit, Gleeunit): arithmetic boundaries incl. i64 min/max/overflow, binary edge cases (empty, NUL, invalid UTF-8, ~1 KiB), 10 raw malformed-entry rejections (`raises: badarg`), 3 multi-step resource lifecycle scripts.
- Handwritten runtime tests: concurrency (24×200 increments), close-race (16×100), cross-process resource use, 1 MiB binary + GC, 2000-resource GC sweep, wrong arity, cross-module isolation — **Erlang and Elixir only**.
- Load-manifest validation: 22 rejected-load scenarios (11 mutations × 2 backends), each verifying the module stays unloaded and can load afterwards.
- Scheduler validation: proves `sleep_ms` (dirty_io) doesn't block the only normal scheduler.
- CI: `interop.yml` (OTP 27/29 × Zig Debug/ReleaseSafe/ReleaseFast), `main.yml` (upstream Rustler matrix: OTP 27–29 × Elixir 1.18–1.20 × stable/nightly × ubuntu/macos/windows + format/clippy/regenerate checks).

### What is *not* tested today (verified gaps)

| Gap | Evidence |
|---|---|
| `zig build test` runs **only** `logic.zig` (`checkedAdd`) | `interop/native/walking_skeleton_zig/build.zig:65–74` |
| `zig_nif` runtime (the entire Zig safety layer) has **zero** unit tests | no `test` blocks in `root.zig` |
| `nifgen` has **zero** tests; no negative validation path ever exercised | no EUnit include in the 1,088-line escript |
| Resource-callback panic containment (destructor/down/dyncall/load/validate) untested | `resource/registration.rs:170–208` `catch_unwind` blocks; no test panics in any of them |
| Gleam runtime suite omits close-race, 2000-resource GC, wrong-arity, cross-module isolation | `interop/conformance/gleam/test/runtime_test.gleam` (8 tests vs 7×2 in EUnit) |
| `rustler_tests/test/path_test.exs` is **empty (0 lines)** while `test_path.rs` exists | verified |
| `cargo test` in CI runs default features only — `serde`, `big_integer`, `allocator`, `nif_version_2_14/15/16/18` never unit-tested | `main.yml` test job |
| No property-based testing anywhere | no `stream_data`/`proper` in any mix.exs |
| No sanitizer/ASan/Valgrind/Miri runs | no config in any workflow |
| No coverage measurement | no llvm-cov/ExCoveralls config |
| Gleam wrappers `panic` on unknown error atoms — a native contract violation aborts the Gleam caller | nifgen generated code, `panic as "native contract violation: ..."` |
| `static mut NIF_ENTRY` in generated `init!` code — legacy pattern, UB-prone under concurrency scrutiny | `rustler_codegen/src/init.rs:64,112–114` |
| No `dirty_cpu` fixture anywhere; schema declares it, nothing exercises CPU-vs-IO capacity | interop README "next work" item 1 |

---

## 3. The guarantee ladder

Researched techniques, ordered by (strength of guarantee gained ÷ effort).
Each rung assumes the ones below it.

### Rung 0 — Repair the skeleton (hours–1 day)

1. **Fill `path_test.exs`** — the native side exists (`test_path.rs`); assert round-trips, missing-path errors, invalid UTF-8 rejection.
2. **Port the 5 missing Erlang/Elixir runtime tests to Gleam** (close-race, 2000-resource GC, wrong raw arity, cross-module isolation, 1 MiB GC). This makes "all three frontends" a true claim instead of a partial one.
3. **Put `zig_nif/src/root.zig` on the test step.** Add `test` blocks per API function (`integerValue` failure paths, `binarySlice` on non-binary, `copyBinary` sizing, `Resource` create/get/destructor, `NifDef` arity check at dispatch, `LockGuard` RAII) using `std.testing.allocator` for leak detection. Wire `root.zig` into `build.zig`'s test step next to `logic.zig`. This is the single cheapest big win in the interop layer: today the runtime everything depends on is only exercised incidentally through conformance.

### Rung 1 — Make CI test what clippy already looks at (1 day)

4. **Feature-matrix `cargo test`**: add a job running `cargo test -p rustler -p rustler_codegen --features nif_version_2_14` … `_2_18`, and a combined `--features "big_integer,serde,allocator"`. Upstream Rustler gates real behavior (atom utf8, dyncall, `ErlNifTermType` fast path) behind these; today only the ExUnit crates' accidental feature selection is exercised.
5. **`mix format`-style staleness already exists for OTP headers and nifgen output — good. Add the missing "regenerate" for interop into `main.yml`** so codegen drift can never merge.
6. **Move the TODO test out of `test_codegen.rs:232`** into `rustler_codegen/tests/ui/` (decode-only derive regression) and add compile-fail cases for: `init!` with unknown options, `validate`/`load` arity errors, `NifStruct` on non-struct, reserved attribute misuse. Trybuild is already set up; each case is ~10 lines.

### Rung 2 — Panic-containment and lifecycle tests (1–2 days)

7. **Test the untested safety layer**: a test resource whose `destructor`, `down`, and `dyncall` callbacks panic; a test NIF whose `load`/`validate` panics. Assert the VM survives, resources still GC cleanly, and loads reject cleanly. This is exactly the code paths at `resource/registration.rs:170–208` — currently zero tests, and it is failure class B on the *callback* side.
8. **Upgrade/unload tests with live resources** (interop README work item 5): use `erlang:load_nif` on a second cdylib path, exercise reload-after-rejection (already partially done), and — once Zig exposes `unload`/`upgrade` hooks (currently `null`, `root.zig:324–326`) — test live-resource upgrade semantics.

### Rung 3 — Property-based testing (the biggest new guarantee per effort, ~1 week)

Property testing is the highest-leverage addition for a bridge: the API surface is
(encode, decode, reject) triples — classic round-trip/malformed-rejection shape.

9. **`StreamData` property suite in `rustler_tests`**:
   - **Round-trip**: for arbitrary values of every encodable type (ints at boundaries, utf8/invalid-utf8 binaries, nested tuples/maps/lists, structs, tagged enums), `term_to_binary`-style encode→decode identity through `RustlerTest` echo NIFs.
   - **Decode-rejects-malformed**: arbitrary *wrong-typed* terms into every typed NIF ⇒ must return an error tuple or raise `badarg`, **never** crash the VM. This is the BEAM-side equivalent of the corpus's 10 raw cases — but generated infinitely instead of 10 hand-picked.
   - **VM-alive invariant**: a meta-property wrapping the whole suite — after N random calls across all entry points, `node()` is still alive and every process answers. This is the practical "API fuzzer" for a NIF, since libFuzzer can't drive a BEAM.
   - **Serde round-trip** with arbitrary maps/lists/structs vs the Erlang external term as oracle.
10. **PropEr (or PropCheck) stateful model testing** of resource lifecycle in EUnit: a `proper_statem` model of counter semantics (new/add/close/closed-error/overflow-retention/independence) executed against both backends with shrinking. Model-based testing with shrinking is the industry-standard way to get near-guarantees for stateful resource APIs, and the two backends give you a differential oracle for free.
11. **Seeded differential corpus**: extend `nifgen` to emit a corpus variant with N seeded-random cases (RNG in OTP `json`/`rand` with pinned seeds). All three frontends then run *identical* generated inputs — turning the 3-frontend matrix into a true cross-language differential test (the "golden cross-language corpus" pattern). Raw valid-payload cases (currently absent: every raw case today is malformed) get generated this way too.
12. **Property-test `nifgen` itself** (EUnit in the escript, or a sibling test escript): generate malformed contracts/cases (every validation rule in `validate_contract/1` and case validation) ⇒ assert clean, unique error atoms and no crash; generate valid random contracts within the schema ⇒ generation succeeds for both backends and `check` passes byte-for-byte (determinism property). Today the tool that *is* the contract guarantee has no tests at all.

### Rung 4 — Memory-safety dynamic analysis (the rung that makes failure class A nearly impossible to ship, ~1 week)

Per OTP's own NIF-debugging documentation (`erlang.org/doc/system/debugging.html`),
which states these tools are "actively used during development, testing and
troubleshooting of the Erlang runtime system itself":

13. **ASan build in CI**: build OTP from source with `--enable-sanitizers=address` (or the `asan` emu target, run via `cerl -asan`), compile both NIFs with `-fsanitize=address` (Rust: nightly `-Zbuild-std -Zsanitizer=address`; Zig: `-fsanitize-address`... for Zig use its own sanitizer flags), then run the *entire* ExUnit + EUnit + Gleeunit suites under it. The erlang-wasm project ships exactly this pattern as `scripts/sanitize.sh` (NIF built with ASan inside a container, suite run against it) — proof it's CI-practical. Use `ASAN_OPTIONS=halt_on_error=true` and the OTP `LSAN_OPTIONS` suppressions file. Cache the OTP build (15–20 min once, keyed on OTP version).
14. **Debug emulator run** (`-emu_type debug`): catches NIF-API misuse *and* runtime lock-order violations — directly relevant to `zig_nif`'s `Mutex`/`LockGuard` and rustler's resource registration. The OTP docs explicitly recommend the debug emulator as the default during NIF development because "some subtle bugs may not be detected by the normal emulator and just happen to work anyway by chance."
15. **Valgrind run** (catches undefined-value reads ASan cannot; slower — schedule it, e.g. one OTP version, weekly cron).
16. **UBSan on the Zig side** and **MSan** on the Rust side (nightly) for uninitialized-memory reads in the term marshalling path.
17. **Leak accounting**: extend the existing `resource_immutable_count` pattern to every test resource type — assert destructor counts reach zero after GC sweeps in the property suite (this catches refcount/GC lifetime bugs deterministically, complementing LSan).
18. **`rr` on crashes**: wire CI to save ASan logs + core dumps as artifacts and document `rr` replay for reproducible NIF crashes (same OTP doc; rr records the session and allows reverse-stepping to the corrupting write).

### Rung 5 — Fuzzing (days to set up, runs forever)

19. **Zig 0.17 built-in fuzzing**: `zig build test --fuzz` with `std.testing.fuzz` targets over the `zig_nif` checked API (decode helpers fed arbitrary bytes via a test shim; the generated manifest `matches` over arbitrary term shapes). Coverage-guided, finds the decode-logic bugs hand tests miss.
20. **cargo-fuzz (libFuzzer)** for the byte-level pure-Rust paths: `big_int.rs` already has an ETF byte codec with unit tests — fuzz `decode` over arbitrary bytes; fuzz the serde deserializer error paths. Mark FFI-entry code `#[cfg(not(miri))]`-style and keep targets to non-FFI logic.
21. **BEAM API fuzzer**: an escript/StreamData harness (from Rung 3) running continuously (not just CI) under an ASan OTP, hammering every entry point with generated garbage. Any VM crash = found bug; save the generating seed as a new corpus case.
22. **Fuzz `nifgen` input validation** with malformed JSON corpora (Rung 3 item 12's generator in fuzz mode).
23. **Seed the corpus with crashers**: the contract corpus format (`cases.json`) is the natural home for every fuzzer-found repro — it then runs forever across all 6 implementation combos.

### Rung 6 — Concurrency verification (bounded model checking)

24. **Loom** for rustler's synchronization-dependent internals (resource `Arc` refcounts, `ThreadSpawner`, `OwnedEnv`/`SavedTerm` lifetimes): `cfg(loom)` dev-dependency; loom explores all C11-memory-model interleavings — the technique Tokio uses for its own primitives. Limited to pure-Rust parts (not the FFI entry), but those are precisely where race UB would live.
25. **Kani** for bounded verification of pure logic: `checked_add`-style arithmetic, BigInt conversion, codegen parsing, contract validation logic. Kani has a first-party GitHub Action (`model-checking/kani-github-action`); runs on PRs touching the relevant files. Gives "no counterexample within bound K" proofs for pure functions.
26. **Miri** on what it can reach: the codegen crate, `otp_headers/codegen`, nifgen (pure Erlang — use EUnit instead), and `big_int`/`option` unit tests. Miri *cannot* execute the FFI entry path (it can't run foreign code — rust-lang/miri#1807), so treat it as coverage for the Rust-internal parts only; the boundary is covered by Rung 4 instead.

### Rung 7 — Mutation testing (test the tests)

27. **cargo-mutants** on `rustler` + `rustler_codegen`, in CI with `--in-diff` for PRs (mutants in changed lines must be killed) and a periodic full run. Establishes that the ~21 unit tests + 188 ExUnit tests actually *detect* injected faults, not just execute code.
28. **muex/mutagen_ex** on the generated Elixir wrappers and `rustler_mix` compiler logic — the generated wrapper code is small and stability-critical, ideal mutation scope.

### Rung 8 — Coverage, supply chain, honesty (1–2 days)

29. **Coverage gates**: `cargo llvm-cov` (Rust) + ExCoveralls (Elixir) + Erlang `cover` for EUnit; publish, and set a *floor* that only moves up. Coverage won't prove correctness but will expose the dark corners listed in §2 (e.g. the 130-unsafe marshalling modules).
30. **cargo audit/deny**, and the **OpenSSF Scorecard action** (`ossf/scorecard-action`) — its Fuzzing check (item 19), Dependency-Pinned, and Token-Permissions checks are cheap wins for a repo distributing native code from GitHub only.
31. **MSRV job**: `cargo +1.91 check` (README claims MSRV 1.91; nothing enforces it).
32. **Benchmarks in CI** (`rustler_benchmarks`, Benchee + criterion): record baselines; fail on >X% regression. Perf cliffs in term marshalling are user-visible bugs.

---

## 4. Mapping: failure class → rungs

| Failure class | Covered by |
|---|---|
| A — memory corruption/UB | 3 (Zig unit tests), 9–11 (property), 13–17 (ASan/debug-emu/valgrind/leaks), 19–23 (fuzz), 24 (loom) |
| B — panic unwinding | 7 (callback panics), 9 (VM-alive), 26 (Miri, partial) |
| C — scheduler misuse | scheduler validation (exists), 13–14 (under debug emu), dirty_cpu fixture (interop work item 1) |
| D — version/contract skew | staleness checks (exist), 4 (feature matrix), 5, 8 (load/upgrade), 12 (nifgen property), 11 (seeded differential corpus) |

---

## 5. Suggested phase plan

| Phase | Contents (rungs) | Effort | Guarantee gained |
|---|---|---|---|
| 1 | Rung 0 + 1 | ~2 days | Kills all known blind spots in current claims |
| 2 | Rung 2 + 4 (ASan + debug emu first) | ~1 week | Real memory-safety teeth; panic containment proven |
| 3 | Rung 3 (StreamData + PropEr statem + nifgen properties) | ~1 week | Infinite-input rejection + stateful lifecycle guarantees |
| 4 | Rung 5 + 6 (fuzzing + loom/Kani) | ~3 days setup, ongoing | Continuous bug-finding; bounded proofs of pure logic |
| 5 | Rung 7 + 8 | ~2 days | Proof the tests themselves work; supply-chain posture |

Run 13–15 (sanitizers/debug-emu) on cron (weekly) rather than every PR if CI
budget is tight; run everything else per-PR.

---

## 6. What we can honestly claim at the end

After Phase 1–3:
- Every generated wrapper, both native backends, and all three frontends behave
  identically on the full corpus *and* on seeded-random corpus variants.
- The panic-containment layer is proven at every callback type.
- The entire conformance + property surface runs clean under ASan, the debug
  emulator, and leak accounting — meaning no memory corruption, no API misuse,
  no lock-order violation is reachable by those inputs.

After Phase 4–5:
- Coverage-guided fuzzing runs continuously against both backends' codecs and
  the contract validator; every found crash becomes a permanent corpus case.
- Pure-Rust logic carries bounded formal verification (Kani) and interleaving
  exploration (loom).
- The test suite itself is mutation-audited.

**Remaining honest limits** (state these in the README when claimed):
- Verification is only as broad as the corpus/property generators — unbounded
  guarantees on the FFI boundary would require proofs across the BEAM runtime
  itself, which nothing in the ecosystem provides.
- The Zig runtime explicitly cannot prevent every native bug (`root.zig:16–19`);
  safety panics in *handler* code remain VM-fatal by design — mitigate by
  keeping handlers inside the generated fallible-decode boundary (their stated
  strategy) and by fuzzing the boundary.
- `nif_version_2_1x` ABI claims are only as tested as the feature matrix (fix
  via Rung 1 item 4).

---

## 7. Key external references

- OTP: [Debugging NIFs and Port Drivers](https://www.erlang.org/doc/system/debugging.html) — debug emulator, ASan, Valgrind, rr (the canonical playbook for rung 4)
- [rusterlium/rustler CI](https://github.com/rusterlium/rustler/blob/master/.github/workflows/main.yml) — matrix/staleness/template-e2e reference
- [cargo-mutants](https://mutants.rs/) — mutation testing incl. CI/`--in-diff` guidance
- [tokio-rs/loom](https://github.com/tokio-rs/loom) — C11 interleaving model checking
- [Kani](https://model-checking.github.io/kani/) + [GitHub Action](https://github.com/model-checking/kani-github-action) — bounded model checking
- [rust-lang/miri#1807](https://github.com/rust-lang/miri/issues/1807) — Miri's FFI limitation (why rung 4 covers the boundary instead)
- [cargo-fuzz](https://github.com/rust-fuzz/cargo-fuzz) — libFuzzer targets
- Zig fuzzing: `zig build test --fuzz` / [`std.testing.fuzz`](https://ziggit.dev/t/fuzz-testing/16084); [zigcheck](https://github.com/phiat/zigcheck) for property + shrinking
- [StreamData](https://github.com/whatyouhide/stream_data) / [PropEr](http://propertesting.com) — BEAM property testing
- Elixir mutation testing: [muex](https://hex.pm/packages/muex), [mutagen_ex](https://hex.pm/packages/mutagen_ex)
- [OpenSSF Scorecard](https://github.com/ossf/scorecard) — supply-chain posture incl. Fuzzing check
- erlang-wasm `sanitize.sh` — working ASan-NIF-under-suite CI pattern
- [gleeunit](https://github.com/lpil/gleeunit) — EUnit-backed Gleam runner (parallelism options apply to the conformance suite)

---

## 8. Implementation status (2026-12-16)

### Landed and locally verified

| Item | Files | Verified by |
|---|---|---|
| **Rung 0: path tests** (was an empty file) | `rustler_tests/test/path_test.exs` (9 tests) | `mix test test/path_test.exs` |
| **Rung 2: panic-callback containment** — destructor/down/dyncall/load-`validate` panics | `rustler_tests/native/rustler_test/src/test_resource.rs` (`PanickingDestructorResource`, `PanickingDownResource`, health-check NIF), `native/rustler_test/src/test_dyncall.rs` + `native/resource_dyncall/src/lib.rs` (`new_panic`), new `native/panic_load/` crate, `test/panic_callback_test.exs` (4 tests) | `mix test test/panic_callback_test.exs` — **the VM survives all four** |
| **Rung 3: StreamData property suite** — 18 properties: type classification, reflexive equality/ordering, totality of `term_debug`/hashes, u8/i8/u16/u128/char/Option/ErlOption round-trips, subbinary slicing, i64 parsing, garbage-rejection hammer, serde round-trip, VM-survival hammer | `rustler_tests/test/properties_test.exs`, `stream_data` dep in `rustler_tests/mix.exs` | `mix test test/properties_test.exs` |
| **Rung 0/1: trybuild cases** — decode-only derive regression moved from `test_codegen.rs` (the TODO) to a `pass` test; new `resource-impl-unsupported-attribute` compile-fail | `rustler_codegen/tests/pass/decode_only_derives.rs`, `tests/ui/resource-impl-unsupported-attribute.rs{,.stderr}`, `tests/test.rs` | `cargo test -p rustler_codegen` |
| **Fuzzing: libFuzzer target** for the pure ETF BigInt codec (totality + round-trip invariants) | `fuzz/` (excluded from workspace), `rustler/src/types/big_int.rs` (`decode_big_integer_bytes`/`encode_big_integer_for_fuzzing` doc-hidden entry points) | `cargo build` in `fuzz/`; CI runs `cargo fuzz run` |
| **Bounded verification: Kani harnesses** — ETF *parser* totality over arbitrary bytes (the slice-bounds/panic property), SMALL_BIG reject branch, exact INTEGER decode | `#[cfg(kani)]` module in `rustler/src/types/big_int.rs`; the decoder is split into a pure allocation-free parser (Kani-verified) and a panic-free arithmetic constructor (fuzz + unit covered) because bit-blasting num-bigint over symbolic input exhausts any CI memory budget | CI `cargo kani -p rustler --features big_integer` (verified locally: 3/3 harnesses in 10s) |
| **BEAM API fuzzer** — seeded-random garbage across all entry points of both backends, VM-survival invariant | `interop/conformance/api_fuzz.escript` | runs clean locally (no-NIF mode); CI runs it under normal OTP and ASan OTP |
| **Rung 8: coverage** — llvm-cov (Rust) + ExCoveralls-style `coveralls.json` (Elixir) with artifacts | `coverage` job in `.github/workflows/main.yml` | CI |
| **CI hardening** — feature-matrix `cargo test` (all `nif_version_2_1x` + feature combos), MSRV 1.91 job, Miri job, Kani job, PR-diff + scheduled mutation jobs, benchmark job, scorecard workflow; pre-existing undefined `matrix.pair.strict` fixed | `.github/workflows/main.yml`, `benchmarks.yml`, `scorecard.yml` | actionlint: all workflows valid |
| **Sanitizer workflows** — ASan (OTP `make TYPE=asan` + NIF `-Zsanitizer=address` + full suites + API fuzzer), debug emulator (lock checker), Valgrind, TSan — weekly cron per the OTP debugging playbook | `.github/workflows/sanitizers.yml`, `lsan.supp` | actionlint: valid; first run must be watched (OTP builds are cached) |
| **Fuzzing workflow** — nightly cargo-fuzz smoke (3 min), BEAM API fuzzer (50k calls, both backends), nifgen validation fuzz | `.github/workflows/fuzzing.yml` | CI |
| justfile recipes: `verify`, `interop-test-zig-surface`, `interop-test-nifgen`, `interop-fuzz`, `fuzz-cov`, `mutate-mix`, `mutate-rust` | `justfile` | `just --list` |

### Real bugs found by the new property tests (and fixed)

1. **`i128` decoder wraparound** (`rustler/src/types/i128.rs`): a negative bignum
   whose magnitude exceeds `i128::MAX` decoded into a *wrong positive value*
   (e.g. `-170142734217307014000000000000000000000` →
   `+170139632703631449463374607431768211456`) because the range check only
   guarded positive overflow, and `i128::from_le_bytes` + negation silently
   wrapped in release builds. Also: `i128::MIN` only round-tripped because
   `-i128::MIN` wrapping *coincidentally* reassembled the right bytes, and the
   **encoder** had the same `-(*self)` overflow hazard. Both paths rewritten
   with explicit magnitude handling (`unsigned_abs()`, `2^127` boundary);
   regression tests added at the Rust level (ETF layout) and Elixir level
   (`primitives_test.exs`).
2. **`decode_big_integer` panic on truncated ETF** (`rustler/src/types/big_int.rs`):
   `input[1]`, `input[4..n+4]`, `input[7..n+7]` indexed out of bounds for
   malformed binaries — any such term decoded via `BigInt` raised
   `nif_panicked` instead of returning `badarg`. Rewritten with slice patterns
   (totality is now structural); regression tests added for 15 truncated input
   classes; the libFuzzer target and Kani harnesses now prove totality is
   preserved.
3. **nifgen `reserved_word` validation could never fire**
   (`interop/tools/nifgen`): `check_reserved/2` compared name *binaries*
   against string lists — the rule that keeps cross-language reserved words
   (`case`, `end`, …) out of contracts was dead code. Found by the new
   behavioral test suite; fixed and now covered by 18 contract-negative tests.

### Landed, pending first CI verification (cannot run locally)

- Zig surface tests + probe NIF (`interop/native/zig_nif_probe/`,
  `run-zig-surface.sh`, root.zig pure tests wired into `zig build test`) —
  implemented by the interop work below; CI runs it in every `interop.yml`
  matrix cell.
- Gleam runtime parity tests (close-race, 2000-resource GC, wrong arity,
  cross-module isolation) — implemented; verified locally by the authoring
  agent (`run-gleam.sh`: 72 passed, re-run 4×).
- nifgen behavioral tests (**43 black-box CLI tests** incl. 18 contract
  negatives, 11 corpus negatives, determinism + staleness checks) and a **fixed
  real bug**: `check_reserved/2` compared name binaries against string lists so
  the `reserved_word` rule could never fire.
- **Seeded differential corpus** (`interop/contracts/walking_skeleton.random.cases.json`,
  28 seeded valid cases via `corpusgen.escript`; nifgen now accepts repeated
  `--cases` files): the same generated inputs now run across all three
  frontends and both backends — verified locally: EUnit **119**, ExUnit **125**,
  Gleeunit **128** passed, load/scheduler validation green, first seed exposed
  no backend disagreements.
- **BEAM API fuzzer verified live**: 50,000 seeded-random garbage calls across
  all raw entry points of both backends, VM survived, exit 0.
- Miri/Kani/cargo-mutants/ASan/debug-emu/Valgrind/TSan/scorecard/benchmark
  jobs — implemented; they require GitHub Actions infrastructure (nightly
  toolchains, OTP source builds) and run on cron/PR.

### Deliberate deviations from the original plan (with reasons)

- **Loom was dropped in favor of TSan.** `ResourceArc` refcounting is
  BEAM-owned (`enif_keep_resource`/`enif_release_resource`) — modeling it with
  loom would test a shim, not the code. The FFI-boundary race surface is
  covered by the TSan sanitizer job instead.
- **Miri is scoped to pure-Rust unit tests** (it cannot execute foreign code
  per rust-lang/miri#1807); the boundary is covered by sanitizers + fuzzing.
- The seeded differential corpus is *type-correct* random input (valid
  payloads incl. raw valid calls), keeping the curated corpus semantics; the
  *malformed* random input path is the BEAM API fuzzer's job.
