if RustlerTest.Helper.has_nif_version("2.17") do
  defmodule PanicLoad do
    @moduledoc """
    NIF module whose `validate` load hook panics.

    Loading must fail cleanly: the module stays unloaded (calls give undef),
    and the VM survives. See `test/panic_callback_test.exs`.
    """
    use Rustler,
      otp_app: :rustler_test,
      crate: :panic_load

    def hello, do: err()

    defp err(), do: :erlang.nif_error(:nif_not_loaded)
  end
end
