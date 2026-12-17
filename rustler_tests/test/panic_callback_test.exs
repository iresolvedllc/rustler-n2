defmodule PanicCallbackTest do
  use ExUnit.Case

  # These tests exercise the `catch_unwind` containment layers in
  # `rustler/src/resource/registration.rs` (destructor/down/dyncall) and in
  # `init!`'s load callback (validate). The BEAM must survive every one.

  test "a panicking destructor does not kill the VM" do
    resource = RustlerTest.panicking_destructor_make()

    # Drop all references and force GC so the destructor runs.
    _ = resource
    :erlang.garbage_collect()
    Process.sleep(100)
    :erlang.garbage_collect()

    # VM is alive and normal NIF/resource paths still work.
    assert RustlerTest.panicking_health_check() == 42
    assert is_reference(RustlerTest.resource_make())
  end

  test "a panicking down callback does not kill the VM" do
    resource = RustlerTest.panicking_down_make()

    spawn(fn ->
      RustlerTest.panicking_down_monitor(resource, self())
      # Die so the down callback fires.
      exit(:boom)
    end)

    Process.sleep(100)

    assert RustlerTest.panicking_health_check() == 42
  end

  @tag :dyncall
  test "a panicking dyncall callback does not kill the VM and reports no send" do
    resource = ResourceDyncall.new_panic(self())

    assert RustlerTest.perform_panic_dyncall(resource, 1, 2, 3) == nil

    # The normal dyncall path still works after the panicking one.
    normal = ResourceDyncall.new(self())
    assert RustlerTest.perform_dyncall(normal, 1, 2, 3) == self()

    assert RustlerTest.panicking_health_check() == 42
  end

  test "a panicking validate hook rejects the load without killing the VM" do
    # A failed @on_load unloads the module: calls give undef.
    assert_raise UndefinedFunctionError, fn ->
      PanicLoad.hello()
    end

    # Module stays unloaded; retrying fails the same way.
    assert_raise UndefinedFunctionError, fn ->
      PanicLoad.hello()
    end

    # VM is fine and other NIFs still work.
    assert RustlerTest.panicking_health_check() == 42
  end
end
