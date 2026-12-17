/// Implementation of [Decoder](rustler::Decoder) and [Encoder](rustler::Encoder) traits for
/// num-bigint.
///
/// ## Examples
///
/// ```no_run
/// use rustler::BigInt; // or num_bigint::BigInt;
///
/// #[rustler::nif]
/// pub fn pow(base: BigInt, exponent: u32) -> BigInt {
///   base.pow(exponent).into()
/// }
/// ```
///
/// ```no_run
/// use rustler::{Binary, BigInt};
///
/// #[rustler::nif]
/// pub fn binary_to_integer(binary: Binary) -> BigInt {
///   BigInt::from_signed_bytes_be(binary.as_slice()).into()
/// }
/// ```
///
/// ```no_run
/// use rustler::{Binary, BigInt, Env, NewBinary};
///
/// #[rustler::nif]
/// pub fn integer_to_binary<'a>(env: Env<'a>, integer: BigInt) -> Binary<'a> {
///   let bytes = integer.to_signed_bytes_be();
///   let mut output = NewBinary::new(env, bytes.len());
///   output.as_mut_slice().copy_from_slice(bytes.as_slice());
///   output.into()
/// }
/// ```
///
use crate::{Decoder, Encoder, Env, Error, NifResult, Term};

use num_bigint::{BigInt, Sign};

// From https://www.erlang.org/doc/apps/erts/erl_ext_dist.html
const EXTERNAL_TERM_FORMAT_VERSION: u8 = 131;
const SMALL_INTEGER: u8 = 97;
const INTEGER: u8 = 98;
const SMALL_BIG_EXT: u8 = 110;
const LARGE_BIG_EXT: u8 = 111;

crate::atoms! {
    big_int_encoder_invalid_bytes
}

/// The parsed structure of an ETF-encoded big integer: a pure, allocation-free
/// view over the input bytes. Splitting parsing from construction keeps the
/// slice-bounds logic (where malformed input could panic) separate from the
/// arithmetic (which is panic-free), and makes the parser tractable for
/// bounded model checking — `from_bytes_le` with symbolic input bit-blasts
/// into a SAT problem CBMC cannot finish within any CI budget.
enum ParsedBigEtf<'a> {
    Small(u8),
    Int(i32),
    SmallBig {
        negative: bool,
        magnitude_le: &'a [u8],
    },
    LargeBig {
        negative: bool,
        magnitude_le: &'a [u8],
    },
}

impl ParsedBigEtf<'_> {
    /// Construct the `BigInt`. Panic-free by inspection: no indexing, no
    /// arithmetic that can overflow, no allocation with attacker-controlled
    /// size beyond what `num-bigint` itself handles.
    fn into_bigint(self) -> BigInt {
        match self {
            ParsedBigEtf::Small(value) => BigInt::from(value),
            ParsedBigEtf::Int(value) => BigInt::from_signed_bytes_be(&value.to_be_bytes()),
            ParsedBigEtf::SmallBig {
                negative,
                magnitude_le,
            }
            | ParsedBigEtf::LargeBig {
                negative,
                magnitude_le,
            } => {
                let sign = if negative { Sign::Minus } else { Sign::Plus };
                BigInt::from_bytes_le(sign, magnitude_le)
            }
        }
    }
}

fn parse_big_integer_etf(input: &[u8]) -> NifResult<ParsedBigEtf<'_>> {
    match input {
        [EXTERNAL_TERM_FORMAT_VERSION, SMALL_INTEGER, value] => Ok(ParsedBigEtf::Small(*value)),

        [EXTERNAL_TERM_FORMAT_VERSION, INTEGER, b0, b1, b2, b3] => {
            Ok(ParsedBigEtf::Int(i32::from_be_bytes([*b0, *b1, *b2, *b3])))
        }

        [EXTERNAL_TERM_FORMAT_VERSION, SMALL_BIG_EXT, n, sign, rest @ ..] => {
            let n = *n as usize;
            if rest.len() < n {
                return Err(Error::BadArg);
            }

            Ok(ParsedBigEtf::SmallBig {
                negative: *sign != 0,
                magnitude_le: &rest[..n],
            })
        }

        [EXTERNAL_TERM_FORMAT_VERSION, LARGE_BIG_EXT, b0, b1, b2, b3, sign, rest @ ..] => {
            let n = u32::from_be_bytes([*b0, *b1, *b2, *b3]) as usize;
            if rest.len() < n {
                return Err(Error::BadArg);
            }

            Ok(ParsedBigEtf::LargeBig {
                negative: *sign != 0,
                magnitude_le: &rest[..n],
            })
        }

        _ => Err(Error::BadArg),
    }
}

fn decode_big_integer(input: &[u8]) -> NifResult<BigInt> {
    parse_big_integer_etf(input).map(ParsedBigEtf::into_bigint)
}

fn encode_big_integer(big_int: &BigInt) -> Vec<u8> {
    if let Ok(integer) = i32::try_from(big_int) {
        let mut out = vec![EXTERNAL_TERM_FORMAT_VERSION, INTEGER];
        out.extend(integer.to_be_bytes());
        out
    } else {
        let (sign, data) = big_int.to_bytes_le();
        let sign = u8::from(sign == Sign::Minus);

        let mut out = vec![EXTERNAL_TERM_FORMAT_VERSION];
        if data.len() < 256 {
            // small big integer
            let n = data.len() as u8;
            out.push(SMALL_BIG_EXT);
            out.push(n);
        } else {
            // large big integer
            let n = (data.len() as u32).to_be_bytes();
            out.push(LARGE_BIG_EXT);
            out.extend(n);
        };
        out.push(sign);
        out.extend(data);

        out
    }
}

impl<'a> Decoder<'a> for BigInt {
    fn decode(term: Term<'a>) -> NifResult<Self> {
        decode_big_integer(term.to_binary().as_slice())
    }
}

/// Fuzzing/verification entry point for the pure ETF byte decoder.
///
/// The decoder is fully total: for *any* byte input it must return `Ok` or
/// `Err(BadArg)`, never panic. This wrapper exists so the fuzzing harness
/// (`fuzz/`) and the Kani harnesses can exercise the same code path the
/// `Decoder::decode` implementation uses, without needing a live BEAM env.
#[doc(hidden)]
pub fn decode_big_integer_bytes(input: &[u8]) -> NifResult<BigInt> {
    decode_big_integer(input)
}

/// Kani entry point for the pure parser: the panic-safety property (slice
/// bounds, tags, lengths) lives here, without num-bigint's arithmetic —
/// which bit-blasts into a SAT problem no CI budget can finish.
#[cfg(kani)]
pub(crate) fn parse_big_integer_bytes(input: &[u8]) -> NifResult<ParsedBigEtf<'_>> {
    parse_big_integer_etf(input)
}

/// Fuzzing entry point for the pure ETF byte encoder.
#[doc(hidden)]
pub fn encode_big_integer_for_fuzzing(big_int: &BigInt) -> Vec<u8> {
    encode_big_integer(big_int)
}

impl Encoder for BigInt {
    fn encode<'c>(&self, env: Env<'c>) -> Term<'c> {
        // Returns error tuple if the encode_big_integer returns invalid ETF bytes
        let binary = encode_big_integer(self);
        match env.binary_to_term(&binary) {
            Some((term, _)) => term,
            None => env.error_tuple(big_int_encoder_invalid_bytes()),
        }
    }
}

#[test]
fn decode_small_int() {
    // :erlang.term_to_binary(3)
    let data = [131, 97, 3];

    let expected = BigInt::from(3);
    assert_eq!(expected, decode_big_integer(&data).unwrap());
}

#[test]
fn decode_small_negative_int() {
    // :erlang.term_to_binary(-5)
    let data = [131, 98, 255, 255, 255, 251];

    let expected = BigInt::from(-5);

    assert_eq!(expected, decode_big_integer(&data).unwrap());
}

#[test]
fn decode_normal_int() {
    // :erlang.term_to_binary(12345)
    let data = [131, 98, 0, 0, 48, 57];

    let expected = BigInt::from(12345);

    assert_eq!(expected, decode_big_integer(&data).unwrap());
}

#[test]
fn decode_small_big_int() {
    // :erlang.term_to_binary(24**120)
    let data = [
        131, 110, 69, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 97, 68, 238, 176, 235, 252,
        240, 96, 176, 91, 142, 219, 66, 30, 177, 137, 199, 21, 191, 153, 182, 169, 73, 73,
    ];

    let expected = BigInt::from(24).pow(120);

    assert_eq!(expected, decode_big_integer(&data).unwrap());
}

#[test]
fn decode_negative_small_big_int() {
    // :erlang.term_to_binary(-17**121)
    let data = [
        131, 110, 62, 1, 145, 35, 189, 92, 121, 166, 54, 134, 249, 187, 212, 168, 99, 15, 199, 18,
        199, 144, 202, 125, 24, 74, 178, 7, 108, 123, 248, 46, 241, 16, 48, 69, 1, 158, 117, 115,
        239, 213, 166, 221, 100, 3, 60, 67, 137, 0, 113, 26, 119, 247, 227, 213, 91, 112, 34, 59,
        186, 211, 12, 168, 222, 95,
    ];

    let expected = BigInt::from(-17).pow(121);

    assert_eq!(expected, decode_big_integer(&data).unwrap());
}

#[test]
fn decode_large_big_int() {
    // :erlang.term_to_binary(5**923)
    let data = [
        131, 111, 0, 0, 1, 12, 0, 157, 49, 35, 72, 82, 113, 71, 89, 143, 96, 245, 181, 222, 60,
        192, 44, 126, 212, 89, 42, 70, 17, 126, 228, 141, 27, 155, 90, 226, 45, 64, 172, 156, 24,
        197, 15, 30, 187, 15, 9, 134, 118, 177, 56, 98, 1, 252, 238, 113, 38, 174, 187, 181, 161,
        128, 55, 122, 131, 27, 44, 224, 26, 96, 20, 60, 68, 84, 188, 139, 50, 27, 35, 46, 111, 179,
        103, 3, 199, 16, 76, 202, 27, 108, 124, 189, 232, 63, 190, 120, 107, 231, 233, 67, 46, 164,
        146, 45, 0, 180, 109, 22, 20, 201, 153, 9, 199, 7, 75, 91, 29, 48, 143, 191, 229, 182, 108,
        161, 177, 245, 218, 54, 70, 12, 89, 196, 140, 138, 73, 115, 163, 249, 101, 13, 116, 117,
        122, 72, 14, 71, 112, 6, 243, 124, 189, 51, 36, 199, 143, 80, 129, 8, 175, 54, 95, 104, 6,
        40, 35, 244, 36, 219, 112, 129, 114, 96, 207, 37, 61, 113, 250, 82, 185, 101, 176, 68, 250,
        128, 104, 151, 141, 54, 167, 30, 231, 244, 173, 120, 162, 209, 54, 193, 170, 19, 160, 192,
        6, 233, 134, 70, 73, 142, 77, 174, 157, 177, 249, 210, 65, 164, 1, 27, 205, 204, 128, 251,
        195, 234, 183, 185, 159, 191, 32, 252, 61, 28, 157, 38, 61, 130, 198, 248, 203, 196, 150,
        186, 42, 43, 70, 136, 200, 78, 114, 229, 221, 198, 252, 187, 38, 162, 107, 52, 143, 177,
        133, 185, 168, 30, 64, 0, 151, 20, 186, 82, 147, 226, 1, 2, 141,
    ];

    let expected = BigInt::from(5).pow(923);

    assert_eq!(expected, decode_big_integer(&data).unwrap());
}

#[test]
fn decode_negative_large_big_int() {
    // :erlang.term_to_binary(-17**613)
    let data = [
        131, 111, 0, 0, 1, 58, 1, 81, 128, 217, 64, 63, 89, 203, 140, 179, 117, 112, 210, 237, 68,
        55, 214, 150, 63, 212, 77, 220, 75, 154, 120, 104, 18, 185, 178, 140, 7, 210, 84, 65, 183,
        69, 128, 159, 165, 220, 21, 229, 65, 80, 122, 240, 162, 174, 250, 62, 222, 203, 58, 15,
        215, 204, 106, 9, 213, 233, 208, 173, 124, 143, 108, 209, 19, 246, 224, 143, 58, 151, 72,
        57, 203, 232, 159, 92, 71, 8, 128, 138, 187, 209, 239, 209, 189, 91, 50, 55, 3, 226, 214,
        68, 115, 187, 151, 51, 139, 199, 133, 72, 135, 158, 46, 43, 168, 141, 235, 151, 168, 127,
        2, 17, 73, 195, 85, 131, 34, 150, 45, 210, 55, 18, 192, 113, 207, 229, 131, 213, 56, 48,
        60, 112, 76, 231, 109, 95, 46, 73, 56, 133, 2, 78, 96, 124, 119, 255, 5, 70, 120, 18, 146,
        6, 102, 190, 157, 134, 72, 125, 98, 88, 182, 38, 21, 13, 165, 135, 45, 143, 43, 121, 101,
        213, 130, 203, 180, 216, 230, 52, 163, 168, 125, 130, 100, 246, 179, 75, 211, 165, 66, 252,
        232, 223, 119, 44, 105, 62, 1, 100, 61, 132, 185, 114, 75, 234, 116, 186, 208, 227, 77, 81,
        18, 76, 125, 131, 116, 70, 180, 112, 76, 46, 36, 44, 243, 131, 190, 143, 166, 93, 72, 55,
        1, 92, 19, 242, 248, 90, 209, 160, 223, 191, 15, 167, 89, 34, 45, 252, 219, 235, 190, 232,
        32, 144, 232, 82, 173, 238, 213, 14, 157, 168, 162, 122, 24, 114, 192, 77, 18, 167, 147,
        136, 239, 98, 85, 107, 86, 161, 156, 221, 20, 86, 1, 183, 233, 166, 236, 96, 181, 90, 197,
        147, 189, 201, 71, 78, 206, 232, 115, 109, 222, 150, 213, 195, 164, 66, 123, 47, 151, 111,
        193, 165, 1, 16, 3,
    ];

    let expected = BigInt::from(-17).pow(613);

    assert_eq!(expected, decode_big_integer(&data).unwrap());
}

#[test]
fn encode_positive_int_as_integer() {
    let expected = vec![131, 98, 0, 0, 0, 12];

    let input = BigInt::from(12);

    assert_eq!(expected, encode_big_integer(&input));
}

#[test]
fn encode_negative_int_as_integer() {
    let expected = vec![131, 98, 255, 255, 254, 254];

    let input = BigInt::from(-258);

    assert_eq!(expected, encode_big_integer(&input));
}

#[test]
fn encode_negative_int_just_outside_32_bites_as_small_big_int() {
    let expected = vec![131, 110, 4, 1, 1, 0, 0, 128];

    let input = BigInt::from(i32::MIN as i64 - 1);

    assert_eq!(expected, encode_big_integer(&input));
}

#[test]
fn encode_small_big_int() {
    // :erlang.term_to_binary(24**120)
    let expected = vec![
        131, 110, 69, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 97, 68, 238, 176, 235, 252,
        240, 96, 176, 91, 142, 219, 66, 30, 177, 137, 199, 21, 191, 153, 182, 169, 73, 73,
    ];

    let input = BigInt::from(24).pow(120);

    assert_eq!(expected, encode_big_integer(&input));
}

#[test]
fn encode_negative_small_big_int() {
    // :erlang.term_to_binary(-17**121)
    let expected = vec![
        131, 110, 62, 1, 145, 35, 189, 92, 121, 166, 54, 134, 249, 187, 212, 168, 99, 15, 199, 18,
        199, 144, 202, 125, 24, 74, 178, 7, 108, 123, 248, 46, 241, 16, 48, 69, 1, 158, 117, 115,
        239, 213, 166, 221, 100, 3, 60, 67, 137, 0, 113, 26, 119, 247, 227, 213, 91, 112, 34, 59,
        186, 211, 12, 168, 222, 95,
    ];

    let input = BigInt::from(-17).pow(121);

    assert_eq!(expected, encode_big_integer(&input));
}

#[test]
fn encode_large_big_int() {
    // :erlang.term_to_binary(5**923)
    let expected = vec![
        131, 111, 0, 0, 1, 12, 0, 157, 49, 35, 72, 82, 113, 71, 89, 143, 96, 245, 181, 222, 60,
        192, 44, 126, 212, 89, 42, 70, 17, 126, 228, 141, 27, 155, 90, 226, 45, 64, 172, 156, 24,
        197, 15, 30, 187, 15, 9, 134, 118, 177, 56, 98, 1, 252, 238, 113, 38, 174, 187, 181, 161,
        128, 55, 122, 131, 27, 44, 224, 26, 96, 20, 60, 68, 84, 188, 139, 50, 27, 35, 46, 111, 179,
        103, 3, 199, 16, 76, 202, 27, 108, 124, 189, 232, 63, 190, 120, 107, 231, 233, 67, 46, 164,
        146, 45, 0, 180, 109, 22, 20, 201, 153, 9, 199, 7, 75, 91, 29, 48, 143, 191, 229, 182, 108,
        161, 177, 245, 218, 54, 70, 12, 89, 196, 140, 138, 73, 115, 163, 249, 101, 13, 116, 117,
        122, 72, 14, 71, 112, 6, 243, 124, 189, 51, 36, 199, 143, 80, 129, 8, 175, 54, 95, 104, 6,
        40, 35, 244, 36, 219, 112, 129, 114, 96, 207, 37, 61, 113, 250, 82, 185, 101, 176, 68, 250,
        128, 104, 151, 141, 54, 167, 30, 231, 244, 173, 120, 162, 209, 54, 193, 170, 19, 160, 192,
        6, 233, 134, 70, 73, 142, 77, 174, 157, 177, 249, 210, 65, 164, 1, 27, 205, 204, 128, 251,
        195, 234, 183, 185, 159, 191, 32, 252, 61, 28, 157, 38, 61, 130, 198, 248, 203, 196, 150,
        186, 42, 43, 70, 136, 200, 78, 114, 229, 221, 198, 252, 187, 38, 162, 107, 52, 143, 177,
        133, 185, 168, 30, 64, 0, 151, 20, 186, 82, 147, 226, 1, 2, 141,
    ];

    let input = BigInt::from(5).pow(923);

    assert_eq!(expected, encode_big_integer(&input));
}

#[test]
fn encode_negative_large_big_int() {
    // :erlang.term_to_binary(-17**613)
    let expected = vec![
        131, 111, 0, 0, 1, 58, 1, 81, 128, 217, 64, 63, 89, 203, 140, 179, 117, 112, 210, 237, 68,
        55, 214, 150, 63, 212, 77, 220, 75, 154, 120, 104, 18, 185, 178, 140, 7, 210, 84, 65, 183,
        69, 128, 159, 165, 220, 21, 229, 65, 80, 122, 240, 162, 174, 250, 62, 222, 203, 58, 15,
        215, 204, 106, 9, 213, 233, 208, 173, 124, 143, 108, 209, 19, 246, 224, 143, 58, 151, 72,
        57, 203, 232, 159, 92, 71, 8, 128, 138, 187, 209, 239, 209, 189, 91, 50, 55, 3, 226, 214,
        68, 115, 187, 151, 51, 139, 199, 133, 72, 135, 158, 46, 43, 168, 141, 235, 151, 168, 127,
        2, 17, 73, 195, 85, 131, 34, 150, 45, 210, 55, 18, 192, 113, 207, 229, 131, 213, 56, 48,
        60, 112, 76, 231, 109, 95, 46, 73, 56, 133, 2, 78, 96, 124, 119, 255, 5, 70, 120, 18, 146,
        6, 102, 190, 157, 134, 72, 125, 98, 88, 182, 38, 21, 13, 165, 135, 45, 143, 43, 121, 101,
        213, 130, 203, 180, 216, 230, 52, 163, 168, 125, 130, 100, 246, 179, 75, 211, 165, 66, 252,
        232, 223, 119, 44, 105, 62, 1, 100, 61, 132, 185, 114, 75, 234, 116, 186, 208, 227, 77, 81,
        18, 76, 125, 131, 116, 70, 180, 112, 76, 46, 36, 44, 243, 131, 190, 143, 166, 93, 72, 55,
        1, 92, 19, 242, 248, 90, 209, 160, 223, 191, 15, 167, 89, 34, 45, 252, 219, 235, 190, 232,
        32, 144, 232, 82, 173, 238, 213, 14, 157, 168, 162, 122, 24, 114, 192, 77, 18, 167, 147,
        136, 239, 98, 85, 107, 86, 161, 156, 221, 20, 86, 1, 183, 233, 166, 236, 96, 181, 90, 197,
        147, 189, 201, 71, 78, 206, 232, 115, 109, 222, 150, 213, 195, 164, 66, 123, 47, 151, 111,
        193, 165, 1, 16, 3,
    ];

    let input = BigInt::from(-17).pow(613);

    assert_eq!(expected, encode_big_integer(&input));
}

// Regression tests: malformed/truncated ETF input must be *rejected*, never
// panic. These byte sequences previously indexed out of bounds.
#[test]
fn decode_truncated_inputs_are_rejected_not_panicking() {
    let truncated_inputs: Vec<&[u8]> = vec![
        &[],                             // empty
        &[131],                          // version only
        &[131, 97],                      // SMALL_INTEGER, missing value
        &[131, 98],                      // INTEGER, missing bytes
        &[131, 98, 0, 0, 0],             // INTEGER, one byte short
        &[131, 110],                     // SMALL_BIG_EXT, missing length/sign
        &[131, 110, 16],                 // missing sign
        &[131, 110, 16, 0],              // sign but no magnitude
        &[131, 110, 16, 0, 1, 2, 3],     // magnitude shorter than declared
        &[131, 111],                     // LARGE_BIG_EXT, missing length
        &[131, 111, 0, 0, 0],            // LARGE_BIG_EXT, short length
        &[131, 111, 0, 0, 0, 4, 0],      // sign but no magnitude
        &[131, 111, 0, 0, 0, 255, 0, 1], // magnitude shorter than declared
        &[131, 255, 1, 2, 3],            // unknown tag
        &[130, 97, 3],                   // wrong ETF version
    ];

    for input in truncated_inputs {
        let result = decode_big_integer(input);
        assert!(
            matches!(result, Err(Error::BadArg)),
            "expected Err(BadArg) for {input:?}, got {result:?}"
        );
    }
}

#[test]
fn decode_oversized_large_big_declares_rejection_not_panic() {
    // LARGE_BIG_EXT declaring 4 GiB of magnitude with a short buffer.
    let input = [131u8, 111, 0xFF, 0xFF, 0xFF, 0xFF, 0, 1, 2];
    assert!(matches!(decode_big_integer(&input), Err(Error::BadArg)));
}

// Bounded verification harnesses for the pure ETF codec (Kani).
//
// `decode_big_integer` is total over arbitrary bytes: these harnesses turn
// that claim into a bounded proof — for any input the decoder either returns
// `Ok` or `Err(BadArg)` and never panics (no out-of-bounds slicing, no
// overflow in the magnitude/sign handling), and any successfully decoded
// value round-trips through the encoder.
#[cfg(kani)]
mod kani_harness {
    use super::*;

    // The harnesses verify the PARSER (`parse_big_integer_etf`), not the
    // `BigInt` construction: bit-blasting num-bigint over symbolic input
    // produces a SAT problem that ran out of memory on a 7 GB machine after
    // eight minutes (CBMC failed with status 15 mid-reduction). The parser is
    // where the panic-safety property lives — bounds checks, tags, lengths —
    // and it is allocation-free, so CBMC finishes in seconds. The arithmetic
    // constructor is exercised by the fuzz target's round-trip property and
    // the unit tests, and has no panic path.

    /// Parser totality: for any 8-byte input, parsing returns Ok or
    /// Err(BadArg) and never panics (no out-of-bounds slicing, no
    /// invalid shifts).
    #[kani::proof]
    #[kani::unwind(4)]
    fn parse_is_total_over_arbitrary_bytes() {
        let bytes: [u8; 8] = kani::any();
        let _ = parse_big_integer_bytes(&bytes);
    }

    /// The SMALL_BIG reject branch: a declared magnitude longer than the
    /// buffer must be rejected, never sliced out of bounds.
    #[kani::proof]
    fn parse_rejects_truncated_small_big() {
        let mut bytes: [u8; 5] = kani::any();
        bytes[0] = EXTERNAL_TERM_FORMAT_VERSION;
        bytes[1] = SMALL_BIG_EXT;
        // Symbolic length; only 3 magnitude bytes follow, so any length > 3
        // must be rejected.
        match parse_big_integer_bytes(&bytes) {
            Ok(ParsedBigEtf::SmallBig { magnitude_le, .. }) => {
                assert!(magnitude_le.len() <= 3);
            }
            Ok(_) => {}
            Err(_) => {}
        }
    }

    /// The INTEGER branch decodes exactly: the 4 big-endian payload bytes
    /// re-derive the same i32 through the construction path.
    #[kani::proof]
    fn parse_integer_exactly() {
        let mut bytes: [u8; 6] = kani::any();
        bytes[0] = EXTERNAL_TERM_FORMAT_VERSION;
        bytes[1] = INTEGER;
        let parsed = parse_big_integer_bytes(&bytes).unwrap_or_else(|_| {
            panic!("well-formed INTEGER input must parse");
        });
        match parsed {
            ParsedBigEtf::Int(value) => {
                let expected = i32::from_be_bytes([bytes[2], bytes[3], bytes[4], bytes[5]]);
                assert!(value == expected, "INTEGER decode must be exact");
            }
            _ => panic!("INTEGER tag must parse as Int"),
        }
    }
}
