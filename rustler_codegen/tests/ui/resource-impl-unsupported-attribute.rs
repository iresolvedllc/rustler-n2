use rustler::resource_impl;

struct TestResource;

#[resource_impl(bogus)]
impl rustler::Resource for TestResource {}

fn main() {}
