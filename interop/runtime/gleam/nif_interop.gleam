//// Typed Gleam interface to the Erlang runtime support for generated wrappers.
////
//// Generated native results are inspected by the Erlang side and returned as
//// scalar Gleam values. Custom Gleam type layouts are never assumed.

import gleam/dynamic.{type Dynamic}

@external(erlang, "nif_interop_gleam_ffi", "is_ok")
pub fn is_ok(raw: Dynamic) -> Bool

@external(erlang, "nif_interop_gleam_ffi", "ok_int")
pub fn ok_int(raw: Dynamic) -> Int

@external(erlang, "nif_interop_gleam_ffi", "ok_binary")
pub fn ok_binary(raw: Dynamic) -> BitArray

@external(erlang, "nif_interop_gleam_ffi", "ok_resource")
pub fn ok_resource(raw: Dynamic) -> Dynamic

@external(erlang, "nif_interop_gleam_ffi", "error_name")
pub fn error_name(raw: Dynamic) -> String

@external(erlang, "nif_interop_gleam_ffi", "expect_ok_unit")
pub fn expect_ok_unit(raw: Dynamic) -> Nil

@external(erlang, "nif_interop_gleam_ffi", "ensure_nif_loaded")
pub fn ensure_nif_loaded(module_name: String, env_var: String) -> Nil

@external(erlang, "nif_interop_gleam_ffi", "b64")
pub fn b64(encoded: String) -> BitArray

@external(erlang, "nif_interop_gleam_ffi", "sub_binary")
pub fn sub_binary(binary: BitArray, position: Int, length: Int) -> BitArray

@external(erlang, "nif_interop_gleam_ffi", "repeat_binary")
pub fn repeat_binary(binary: BitArray, count: Int) -> BitArray

@external(erlang, "nif_interop_gleam_ffi", "garbage_collect")
pub fn garbage_collect() -> Nil

@external(erlang, "nif_interop_gleam_ffi", "int_")
pub fn int_(value: Int) -> Dynamic

@external(erlang, "nif_interop_gleam_ffi", "float_")
pub fn float_(value: Float) -> Dynamic

@external(erlang, "nif_interop_gleam_ffi", "atom_")
pub fn atom_(value: String) -> Dynamic

@external(erlang, "nif_interop_gleam_ffi", "list_")
pub fn list_(values: List(Dynamic)) -> Dynamic

@external(erlang, "nif_interop_gleam_ffi", "assert_badarg")
pub fn assert_badarg(fun: fn() -> a) -> Nil

@external(erlang, "nif_interop_gleam_ffi", "run_concurrently")
pub fn run_concurrently(fun: fn() -> a, workers: Int) -> Nil

/// Runs Workers processes executing increment at the same time as one process
/// executing close, waits for all of them and re-raises any failure in the
/// caller. Used by close-race tests: every increment outcome must be defined
/// (Ok or the native closed error) and the close itself must succeed.
@external(erlang, "nif_interop_gleam_ffi", "run_concurrently_with_closer")
pub fn run_concurrently_with_closer(
  increment: fn() -> a,
  close: fn() -> b,
  workers: Int,
) -> Nil

/// Identity escape hatch for values whose Gleam types are statically distinct
/// but share a runtime representation, such as two generated wrappers' opaque
/// handles. Handing one backend's resource to another backend's wrapper
/// through it must be rejected by the native side with badarg.
@external(erlang, "nif_interop_gleam_ffi", "coerce")
pub fn unsafe_coerce(value: a) -> b

/// Calls the named raw native function with the given arguments and expects
/// the Erlang side to raise undef, as a call with an arity the module does not
/// export does. Gleam cannot express a wrong-arity call, so tests go through
/// this helper.
@external(erlang, "nif_interop_gleam_ffi", "call_undefined")
pub fn assert_undef(
  module_name: String,
  function_name: String,
  arguments: List(Dynamic),
) -> Nil
