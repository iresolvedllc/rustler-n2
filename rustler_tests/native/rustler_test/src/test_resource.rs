use rustler::{Binary, Env, LocalPid, Monitor, Resource, ResourceArc};
use std::sync::{Mutex, OnceLock, RwLock};

pub struct TestResource {
    test_field: RwLock<i32>,
}

#[rustler::resource_impl]
impl Resource for TestResource {}

struct TestMonitorResourceInner {
    mon: Option<Monitor>,
    down_called: bool,
}

pub struct TestMonitorResource {
    inner: Mutex<TestMonitorResourceInner>,
}

#[rustler::resource_impl(register = true, name = "monitor")]
impl Resource for TestMonitorResource {
    fn down<'a>(&'a self, _env: Env<'a>, _pid: LocalPid, mon: Monitor) {
        let mut inner = self.inner.lock().unwrap();
        assert!(Some(mon) == inner.mon);
        inner.down_called = true;
    }
}

/// This one is designed to look more like pointer data, to increase the
/// chance of segfaults if the implementation is wrong.
#[derive(Debug)]
pub struct ImmutableResource {
    a: u32,
    b: u32,
}

#[rustler::resource_impl(register = false)]
impl Resource for ImmutableResource {}

pub struct WithBinaries {
    a: [u8; 10],
    b: Vec<u8>,
}

impl Resource for WithBinaries {}

/// Resources whose callbacks panic. The BEAM must survive all of these: the
/// registration layer wraps destructor/down/dyncall in catch_unwind.
pub struct PanickingDestructorResource;

#[rustler::resource_impl(register = false)]
impl Resource for PanickingDestructorResource {
    fn destructor(self, _env: Env<'_>) {
        panic!("panicking destructor test");
    }
}

pub struct PanickingDownResource {
    inner: Mutex<Option<Monitor>>,
}

#[rustler::resource_impl(register = false)]
impl Resource for PanickingDownResource {
    fn down<'a>(&'a self, _env: Env<'a>, _pid: LocalPid, _mon: Monitor) {
        panic!("panicking down callback test");
    }
}

#[rustler::nif]
pub fn panicking_destructor_make() -> ResourceArc<PanickingDestructorResource> {
    PanickingDestructorResource.into()
}

#[rustler::nif]
pub fn panicking_down_make() -> ResourceArc<PanickingDownResource> {
    PanickingDownResource {
        inner: Mutex::new(None),
    }
    .into()
}

#[rustler::nif]
pub fn panicking_down_monitor(
    env: Env,
    resource: ResourceArc<PanickingDownResource>,
    pid: LocalPid,
) -> &'static str {
    let mut inner = resource.inner.lock().unwrap();
    *inner = env.monitor(&resource, &pid);
    assert!(inner.is_some());
    "ok"
}

/// A plain resource used to prove the VM is still healthy after a callback
/// panicked (set/get round-trip).
#[rustler::nif]
pub fn panicking_health_check() -> i32 {
    let resource = ResourceArc::new(TestResource {
        test_field: RwLock::new(41),
    });
    *resource.test_field.write().unwrap() = 42;
    let value = *resource.test_field.read().unwrap();
    value
}

pub fn on_load(env: Env) -> bool {
    env.register::<WithBinaries>().is_ok()
        && env.register::<ImmutableResource>().is_ok()
        && env.register::<PanickingDestructorResource>().is_ok()
        && env.register::<PanickingDownResource>().is_ok()
}

#[rustler::nif]
pub fn resource_make() -> ResourceArc<TestResource> {
    ResourceArc::new(TestResource {
        test_field: RwLock::new(0),
    })
}

#[rustler::nif]
pub fn resource_set_integer_field(resource: ResourceArc<TestResource>, n: i32) -> &'static str {
    let mut test_field = resource.test_field.write().unwrap();
    *test_field = n;

    "ok"
}

#[rustler::nif]
pub fn resource_get_integer_field(resource: ResourceArc<TestResource>) -> i32 {
    *resource.test_field.read().unwrap()
}

use std::sync::atomic::{AtomicUsize, Ordering};

fn get_count() -> &'static AtomicUsize {
    static COUNT: OnceLock<AtomicUsize> = OnceLock::new();
    COUNT.get_or_init(|| AtomicUsize::new(0))
}

fn get_static_bin() -> &'static [u8; 10] {
    static STATIC_BIN: OnceLock<[u8; 10]> = OnceLock::new();
    STATIC_BIN.get_or_init(|| [0, 1, 2, 3, 4, 5, 6, 7, 8, 9])
}

impl ImmutableResource {
    fn new(u: u32) -> ImmutableResource {
        get_count().fetch_add(1, Ordering::SeqCst);
        ImmutableResource { a: u, b: !u }
    }
}

impl Drop for ImmutableResource {
    fn drop(&mut self) {
        assert_eq!(self.a, !self.b);
        self.b = self.a;
        get_count().fetch_sub(1, Ordering::SeqCst);
    }
}

#[rustler::nif]
pub fn resource_make_immutable(u: u32) -> ResourceArc<ImmutableResource> {
    ResourceArc::new(ImmutableResource::new(u))
}

// Count how many instances of `ImmutableResource` are currently alive globally.
#[rustler::nif]
pub fn resource_immutable_count() -> u32 {
    get_count().load(Ordering::SeqCst) as u32
}

#[rustler::nif]
pub fn monitor_resource_make() -> ResourceArc<TestMonitorResource> {
    TestMonitorResource {
        inner: Mutex::new(TestMonitorResourceInner {
            mon: None,
            down_called: false,
        }),
    }
    .into()
}

#[rustler::nif]
pub fn resource_make_with_binaries() -> ResourceArc<WithBinaries> {
    WithBinaries {
        a: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9],
        b: vec![0, 1, 2, 3, 4, 5, 6, 7, 8, 9],
    }
    .into()
}

#[rustler::nif]
pub fn resource_make_binaries(
    env: Env,
    resource: ResourceArc<WithBinaries>,
) -> (Binary, Binary, Binary) {
    (
        // From slice (embedded in T)
        resource.make_binary(env, |w| &w.a),
        // From vec (on the heap)
        resource.make_binary(env, |w| &w.b),
        // From static
        resource.make_binary(env, |_| get_static_bin()),
    )
}

#[rustler::nif]
pub fn monitor_resource_monitor(
    env: Env,
    resource: ResourceArc<TestMonitorResource>,
    pid: LocalPid,
) {
    let mut inner = resource.inner.lock().unwrap();
    inner.mon = env.monitor(&resource, &pid);
    assert!(inner.mon.is_some());
    inner.down_called = false;
}

#[rustler::nif]
pub fn monitor_resource_down_called(resource: ResourceArc<TestMonitorResource>) -> bool {
    resource.inner.lock().unwrap().down_called
}

#[rustler::nif]
pub fn monitor_resource_demonitor(env: Env, resource: ResourceArc<TestMonitorResource>) -> bool {
    let inner = resource.inner.lock().unwrap();
    env.demonitor(&resource, inner.mon.as_ref().unwrap())
}
