ExUnit.start()

rust_path =
  System.get_env("WALKING_SKELETON_RUST_PATH") ||
    Path.expand("../../../../target/debug/libwalking_skeleton_rust_nif", __DIR__)

zig_path =
  System.get_env("WALKING_SKELETON_ZIG_PATH") ||
    Path.expand("../../../native/walking_skeleton_zig/zig-out/lib/libwalking_skeleton_zig_nif", __DIR__)

:ok = :walking_skeleton_rust_nif.load(String.to_charlist(rust_path))
:ok = :walking_skeleton_zig_nif.load(String.to_charlist(zig_path))
