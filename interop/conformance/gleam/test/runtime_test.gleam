import gleeunit/should
import nif_interop
import walking_skeleton_rust as rust
import walking_skeleton_zig as zig

fn increment_rust_many(counter: rust.Counter, remaining: Int) -> Nil {
  case remaining {
    0 -> Nil
    _ ->
      case rust.counter_add(counter, 1) {
        Ok(_) -> increment_rust_many(counter, remaining - 1)
        Error(_) -> panic as "rust counter increment failed unexpectedly"
      }
  }
}

fn increment_zig_many(counter: zig.Counter, remaining: Int) -> Nil {
  case remaining {
    0 -> Nil
    _ ->
      case zig.counter_add(counter, 1) {
        Ok(_) -> increment_zig_many(counter, remaining - 1)
        Error(_) -> panic as "zig counter increment failed unexpectedly"
      }
  }
}

fn increment_rust(counter: rust.Counter, delta: Int) -> Nil {
  case rust.counter_add(counter, delta) {
    Ok(_) -> Nil
    Error(_) -> panic as "rust counter increment failed unexpectedly"
  }
}

fn increment_zig(counter: zig.Counter, delta: Int) -> Nil {
  case zig.counter_add(counter, delta) {
    Ok(_) -> Nil
    Error(_) -> panic as "zig counter increment failed unexpectedly"
  }
}

pub fn rust_concurrent_increments_are_atomic_test() {
  rust.ensure_loaded()
  let counter = rust.counter_new(0)
  nif_interop.run_concurrently(fn() { increment_rust_many(counter, 200) }, 24)
  rust.counter_add(counter, 0) |> should.equal(Ok(4800))
}

pub fn zig_concurrent_increments_are_atomic_test() {
  zig.ensure_loaded()
  let counter = zig.counter_new(0)
  nif_interop.run_concurrently(fn() { increment_zig_many(counter, 200) }, 24)
  zig.counter_add(counter, 0) |> should.equal(Ok(4800))
}

pub fn rust_resource_remains_valid_across_processes_test() {
  rust.ensure_loaded()
  let counter = rust.counter_new(1)
  nif_interop.run_concurrently(fn() { increment_rust(counter, 4) }, 1)
  rust.counter_add(counter, 1) |> should.equal(Ok(6))
}

pub fn zig_resource_remains_valid_across_processes_test() {
  zig.ensure_loaded()
  let counter = zig.counter_new(1)
  nif_interop.run_concurrently(fn() { increment_zig(counter, 4) }, 1)
  zig.counter_add(counter, 1) |> should.equal(Ok(6))
}

pub fn rust_binaries_survive_subbinary_slicing_and_gc_test() {
  rust.ensure_loaded()
  // 8 bytes repeated 131072 times: one mebibyte.
  let large = nif_interop.repeat_binary(nif_interop.b64("AAECA/+AQCA="), 131072)
  let slice = nif_interop.sub_binary(large, 123, 8193)
  rust.echo_binary(slice) |> should.equal(slice)
  nif_interop.garbage_collect()
  rust.echo_binary(large) |> should.equal(large)
  rust.echo_binary(slice) |> should.equal(slice)
}

pub fn zig_binaries_survive_subbinary_slicing_and_gc_test() {
  zig.ensure_loaded()
  let large = nif_interop.repeat_binary(nif_interop.b64("AAECA/+AQCA="), 131072)
  let slice = nif_interop.sub_binary(large, 123, 8193)
  zig.echo_binary(slice) |> should.equal(slice)
  nif_interop.garbage_collect()
  zig.echo_binary(large) |> should.equal(large)
  zig.echo_binary(slice) |> should.equal(slice)
}

pub fn rust_ensure_loaded_is_safe_under_concurrency_test() {
  nif_interop.run_concurrently(fn() { rust.ensure_loaded() }, 16)
}

pub fn zig_ensure_loaded_is_safe_under_concurrency_test() {
  nif_interop.run_concurrently(fn() { zig.ensure_loaded() }, 16)
}
