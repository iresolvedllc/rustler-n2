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
            --backend $backend \
            --out interop/generated/walking_skeleton/$backend; \
    done

interop-check-generated:
    for backend in rust zig; do \
        escript interop/tools/nifgen check \
            interop/contracts/walking_skeleton.json \
            interop/contracts/walking_skeleton.cases.json \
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
