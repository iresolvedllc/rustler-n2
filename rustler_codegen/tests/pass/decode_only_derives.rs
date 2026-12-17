// Regression test (moved from rustler_tests/native/rustler_test/src/test_codegen.rs):
// the `#[rustler(decode)]`-only configuration must compile for every derive.
use rustler::{NifMap, NifRecord, NifStruct, NifTaggedEnum, NifTuple, NifUnitEnum};

#[derive(NifMap)]
#[rustler(decode)]
struct TestMap {}

#[derive(NifRecord)]
#[tag = "test_rec"]
#[rustler(decode)]
struct TestRec {}

#[derive(NifTuple)]
#[rustler(decode)]
struct TestTuple {}

#[derive(NifStruct)]
#[module = "TestStruct"]
#[rustler(decode)]
struct TestStruct {}

#[derive(NifUnitEnum)]
#[rustler(decode)]
enum TestUnitEnum {}

#[derive(NifTaggedEnum)]
#[rustler(decode)]
enum TestTaggedEnum {}

fn main() {}
