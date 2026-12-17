//! A NIF module whose `validate` load hook panics.
//!
//! `init!` wraps the validate callback in `catch_unwind`
//! (`codegen_runtime::handle_nif_init_call`), so the panic must be contained:
//! loading fails cleanly, the module stays unloaded, and the VM survives.
//! Exercised by `rustler_tests/test/panic_callback_test.exs`.

#[rustler::nif]
fn hello() -> &'static str {
    "hello from panic_load"
}

fn validate(_env: rustler::Env, _load_info: rustler::Term) -> bool {
    panic!("panicking validate hook test");
}

rustler::init!("Elixir.PanicLoad", validate = validate);
