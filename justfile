default:
    @just --choose

build:
    cargo build
    cd rustler_mix && mix deps.get && mix compile

test:
    cargo test -q
    cd rustler_mix && mix deps.get && mix test
    cd rustler_tests && mix deps.get && mix test

test-all: test
    cd rustler_mix && ./test.sh

check-format:
    cargo fmt --all -- --check
    mix format --check-formatted

format:
    cargo fmt --all
    mix format

lint:
    cargo clippy --all-targets --all-features
    cd rustler_mix && mix credo --strict

regenerate:
    rustler/otp_headers/update.sh

# --- Interop walking skeleton ------------------------------------------------

interop-generate:
    for backend in rust zig; do \
        escript interop/tools/nifgen generate \
            interop/contracts/walking_skeleton.json \
            interop/contracts/walking_skeleton.cases.json \
            --cases interop/contracts/walking_skeleton.random.cases.json \
            --backend $backend \
            --out interop/generated/walking_skeleton/$backend; \
    done

interop-check-generated:
    for backend in rust zig; do \
        escript interop/tools/nifgen check \
            interop/contracts/walking_skeleton.json \
            interop/contracts/walking_skeleton.cases.json \
            --cases interop/contracts/walking_skeleton.random.cases.json \
            --backend $backend \
            --out interop/generated/walking_skeleton/$backend; \
    done

interop-build-rust:
    cargo build -p walking_skeleton_rust_nif

interop-build-zig:
    cd interop/native/walking_skeleton_zig && zig build -Doptimize=ReleaseSafe

interop-build: interop-build-rust interop-build-zig

interop-test-zig:
    cd interop/native/walking_skeleton_zig && zig build test

interop-test: interop-check-generated interop-build interop-test-zig
    ./interop/conformance/run-erlang.sh
    ./interop/conformance/run-elixir.sh
    ./interop/conformance/run-gleam.sh
    ./interop/conformance/run-load-validation.sh
    ./interop/conformance/run-scheduler-validation.sh

# BEAM-driven unit tests for the zig_nif runtime surface
interop-test-zig-surface:
    cd interop/native/zig_nif_probe && zig build
    ./interop/conformance/run-zig-surface.sh

# Behavioral tests for the nifgen contract validator (negative + determinism)
interop-test-nifgen:
    escript interop/tools/nifgen_test.escript

# BEAM-side NIF API fuzzer (survival invariant against both backends)
interop-fuzz iterations="50000" seed="20261216":
    escript interop/conformance/api_fuzz.escript {{iterations}} {{seed}} \
        target/debug/libwalking_skeleton_rust_nif:rust \
        interop/native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif:zig

# Smoke-run the libFuzzer target for the ETF codec (needs cargo-fuzz + nightly)
fuzz-cov duration="180":
    cd fuzz && cargo fuzz run big_integer_etf -- -max_len=64 -max_total_time={{duration}}

# Full local verification battery: everything that does not need
# instrumented toolchains
verify: test
    RUSTFLAGS="-Zcodegen-backend=llvm" cargo test -p rustler --lib --features big_integer
    cd rustler_tests && mix test
    interop-check-generated
    interop-test-zig-surface
    interop-test-nifgen

# Mutation testing: Elixir side (Mix compiler logic). CI runs the Rust side
# via cargo-mutants on PR diffs; this runs the full muex sweep locally.
mutate-mix:
    cd rustler_mix && mix deps.get && mix muex --all

# Mutation testing: Rust side, full workspace sweep (slow; CI runs PR-diff
# scoped mutants). See .github/workflows/main.yml mutation job.
mutate-rust:
    cargo mutants --workspace --timeout 120 --no-shuffle --exclude-re "target|fuzz|tests/ui"
