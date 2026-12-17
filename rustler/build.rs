fn main() {
    // Kani's compiler sets `cfg(kani)` when verifying; declare it so the
    // `#[cfg(kani)]` verification harnesses don't produce unexpected-cfg
    // warnings.
    println!("cargo::rustc-check-cfg=cfg(kani)");
}
