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

// In the close race both Ok and Error(Closed) are defined outcomes, so every
// attempt is made even once the counter has been closed; anything else (for
// example an overflow or an unknown native error) is a violation.
fn increment_rust_racing(counter: rust.Counter, remaining: Int) -> Nil {
  case remaining {
    0 -> Nil
    _ ->
      case rust.counter_add(counter, 1) {
        Ok(_) -> increment_rust_racing(counter, remaining - 1)
        Error(rust.CounterAddClosed) ->
          increment_rust_racing(counter, remaining - 1)
        Error(_) ->
          panic as "rust counter returned an unexpected error during the close race"
      }
  }
}

fn increment_zig_racing(counter: zig.Counter, remaining: Int) -> Nil {
  case remaining {
    0 -> Nil
    _ ->
      case zig.counter_add(counter, 1) {
        Ok(_) -> increment_zig_racing(counter, remaining - 1)
        Error(zig.CounterAddClosed) ->
          increment_zig_racing(counter, remaining - 1)
        Error(_) ->
          panic as "zig counter returned an unexpected error during the close race"
      }
  }
}

// Creates total counters: even indices are closed immediately, odd indices are
// abandoned after one checked increment. Earlier counters are only referenced
// by discarded frames once the recursion moves on, so a later garbage_collect
// can collect them.
fn create_rust_counters(index: Int, total: Int) -> Nil {
  case index <= total {
    False -> Nil
    True -> {
      let counter = rust.counter_new(index)
      case index % 2 {
        0 -> {
          rust.counter_close(counter)
          create_rust_counters(index + 1, total)
        }
        _ -> {
          case rust.counter_add(counter, 1) {
            Ok(value) -> value |> should.equal(index + 1)
            Error(_) ->
              panic as "rust abandoned counter increment failed unexpectedly"
          }
          create_rust_counters(index + 1, total)
        }
      }
    }
  }
}

fn create_zig_counters(index: Int, total: Int) -> Nil {
  case index <= total {
    False -> Nil
    True -> {
      let counter = zig.counter_new(index)
      case index % 2 {
        0 -> {
          zig.counter_close(counter)
          create_zig_counters(index + 1, total)
        }
        _ -> {
          case zig.counter_add(counter, 1) {
            Ok(value) -> value |> should.equal(index + 1)
            Error(_) ->
              panic as "zig abandoned counter increment failed unexpectedly"
          }
          create_zig_counters(index + 1, total)
        }
      }
    }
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

pub fn rust_close_racing_with_increments_has_defined_outcomes_test() {
  rust.ensure_loaded()
  let counter = rust.counter_new(0)
  nif_interop.run_concurrently_with_closer(
    fn() { increment_rust_racing(counter, 100) },
    fn() { rust.counter_close(counter) },
    16,
  )
  rust.counter_add(counter, 1) |> should.equal(Error(rust.CounterAddClosed))
}

pub fn zig_close_racing_with_increments_has_defined_outcomes_test() {
  zig.ensure_loaded()
  let counter = zig.counter_new(0)
  nif_interop.run_concurrently_with_closer(
    fn() { increment_zig_racing(counter, 100) },
    fn() { zig.counter_close(counter) },
    16,
  )
  zig.counter_add(counter, 1) |> should.equal(Error(zig.CounterAddClosed))
}

pub fn rust_abandoned_and_closed_resources_survive_gc_test() {
  rust.ensure_loaded()
  create_rust_counters(1, 2000)
  nif_interop.garbage_collect()
  let kept = rust.counter_new(7)
  rust.counter_add(kept, 1) |> should.equal(Ok(8))
  let closed = rust.counter_new(0)
  rust.counter_close(closed)
  nif_interop.garbage_collect()
  rust.counter_add(closed, 1) |> should.equal(Error(rust.CounterAddClosed))
}

pub fn zig_abandoned_and_closed_resources_survive_gc_test() {
  zig.ensure_loaded()
  create_zig_counters(1, 2000)
  nif_interop.garbage_collect()
  let kept = zig.counter_new(7)
  zig.counter_add(kept, 1) |> should.equal(Ok(8))
  let closed = zig.counter_new(0)
  zig.counter_close(closed)
  nif_interop.garbage_collect()
  zig.counter_add(closed, 1) |> should.equal(Error(zig.CounterAddClosed))
}

pub fn rust_wrong_raw_arity_is_rejected_test() {
  rust.ensure_loaded()
  nif_interop.assert_undef("walking_skeleton_rust_nif", "add", [
    nif_interop.int_(1),
  ])
}

pub fn zig_wrong_raw_arity_is_rejected_test() {
  zig.ensure_loaded()
  nif_interop.assert_undef("walking_skeleton_zig_nif", "add", [
    nif_interop.int_(1),
  ])
}

pub fn rust_resource_types_are_isolated_between_native_modules_test() {
  rust.ensure_loaded()
  zig.ensure_loaded()
  let rust_counter = rust.counter_new(1)
  // A rust counter handed to the zig wrapper must be rejected with badarg.
  nif_interop.assert_badarg(fn() {
    zig.counter_add(nif_interop.unsafe_coerce(rust_counter), 1)
  })
  // While the rust wrapper keeps working with its own counter.
  rust.counter_add(rust_counter, 1) |> should.equal(Ok(2))
}

pub fn zig_resource_types_are_isolated_between_native_modules_test() {
  zig.ensure_loaded()
  rust.ensure_loaded()
  let zig_counter = zig.counter_new(1)
  // A zig counter handed to the rust wrapper must be rejected with badarg.
  nif_interop.assert_badarg(fn() {
    rust.counter_add(nif_interop.unsafe_coerce(zig_counter), 1)
  })
  // While the zig wrapper keeps working with its own counter.
  zig.counter_add(zig_counter, 1) |> should.equal(Ok(2))
}
