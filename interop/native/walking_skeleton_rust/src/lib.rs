use std::sync::Mutex;
use std::time::Duration;

use rustler::{Atom, Binary, Env, ResourceArc, Term};

mod atoms {
    rustler::atoms! {
        overflow,
        closed,
        invalid_duration,
    }
}

mod contract_manifest {
    include!("../../../generated/walking_skeleton/rust/native/manifest.rs");
}

struct Counter {
    value: Mutex<Option<i64>>,
}

#[rustler::resource_impl]
impl rustler::Resource for Counter {}

fn checked_add(a: i64, b: i64) -> Option<i64> {
    a.checked_add(b)
}

#[rustler::nif]
fn add(a: i64, b: i64) -> Result<i64, Atom> {
    checked_add(a, b).ok_or_else(atoms::overflow)
}

#[rustler::nif]
fn echo_binary<'a>(data: Binary<'a>) -> Binary<'a> {
    data
}

#[rustler::nif]
fn counter_new(initial: i64) -> ResourceArc<Counter> {
    ResourceArc::new(Counter {
        value: Mutex::new(Some(initial)),
    })
}

#[rustler::nif]
fn counter_add(counter: ResourceArc<Counter>, delta: i64) -> Result<i64, Atom> {
    let mut guard = counter
        .value
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    match *guard {
        None => Err(atoms::closed()),
        Some(value) => match checked_add(value, delta) {
            Some(next) => {
                *guard = Some(next);
                Ok(next)
            }
            None => Err(atoms::overflow()),
        },
    }
}

#[rustler::nif(schedule = "DirtyIo")]
fn sleep_ms(milliseconds: i64) -> Result<i64, Atom> {
    if milliseconds < 0 {
        return Err(atoms::invalid_duration());
    }
    std::thread::sleep(Duration::from_millis(milliseconds as u64));
    Ok(milliseconds)
}

#[rustler::nif]
fn counter_close(counter: ResourceArc<Counter>) -> Atom {
    let mut guard = counter
        .value
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    *guard = None;
    rustler::types::atom::ok()
}

fn validate_load_info(_env: Env, load_info: Term) -> bool {
    if contract_manifest::matches(load_info) && contract_manifest::nifs_match() {
        true
    } else {
        eprintln!(
            "nif load rejected for {}: contract/ABI manifest mismatch (or registered NIF table mismatch)",
            contract_manifest::RAW_MODULE
        );
        false
    }
}

rustler::init!("walking_skeleton_rust_nif", validate = validate_load_info);
