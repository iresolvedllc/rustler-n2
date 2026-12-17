//! Fuzz target for the BigInt ETF byte decoder.
//!
//! Invariant: `decode_big_integer_bytes` is **total** — for any byte input it
//! returns `Ok(_)` or `Err(BadArg)` and never panics. Additionally, any value
//! that decodes successfully must round-trip through the encoder back to the
//! same value (the encoder/decoder are exact inverses for representable
//! integers).
//!
//! Run with: `cargo fuzz run big_integer_etf -- -max_len=64`
#![no_main]

use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    match rustler::types::big_int::decode_big_integer_bytes(data) {
        Err(_) => {}
        Ok(value) => {
            // Round-trip: re-encode and decode must return the same value.
            let encoded = rustler::types::big_int::encode_big_integer_for_fuzzing(&value);
            let decoded = rustler::types::big_int::decode_big_integer_bytes(&encoded)
                .expect("encoder output must always decode");
            assert_eq!(decoded, value, "round-trip mismatch for input {data:?}");
        }
    }
});
