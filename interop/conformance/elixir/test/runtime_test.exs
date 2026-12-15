defmodule WalkingSkeletonRuntimeTest do
  use ExUnit.Case, async: true

  for {name, nif, raw} <- [
        {"rust", WalkingSkeletonRust, :walking_skeleton_rust_nif},
        {"zig", WalkingSkeletonZig, :walking_skeleton_zig_nif}
      ] do
    @nif nif
    @raw raw

    test "#{name}: concurrent increments are atomic" do
      counter = @nif.counter_new(0)

      results =
        1..24
        |> Task.async_stream(
          fn _ ->
            Enum.each(1..200, fn _ ->
              {:ok, _} = @nif.counter_add(counter, 1)
            end)
          end,
          max_concurrency: 24,
          timeout: 60_000
        )
        |> Enum.to_list()

      assert Enum.all?(results, &match?({:ok, :ok}, &1))
      assert {:ok, 4800} = @nif.counter_add(counter, 0)
    end

    test "#{name}: close racing with increments has defined outcomes" do
      counter = @nif.counter_new(0)

      incrementers =
        Task.async_stream(
          1..16,
          fn _ ->
            Enum.map(1..100, fn _ -> @nif.counter_add(counter, 1) end)
          end,
          max_concurrency: 16,
          timeout: 60_000
        )

      closer = Task.async(fn -> @nif.counter_close(counter) end)

      results =
        incrementers
        |> Enum.flat_map(fn {:ok, values} -> values end)

      assert Enum.all?(results, fn
               {:ok, value} when is_integer(value) -> true
               {:error, :closed} -> true
               _ -> false
             end)

      assert :ok = Task.await(closer, 30_000)
      assert {:error, :closed} = @nif.counter_add(counter, 1)
    end

    test "#{name}: a resource remains valid across processes" do
      counter = @nif.counter_new(1)
      assert {:ok, 5} = Task.async(fn -> @nif.counter_add(counter, 4) end) |> Task.await()
      assert {:ok, 6} = @nif.counter_add(counter, 1)
    end

    test "#{name}: binaries survive subbinary slicing and garbage collection" do
      large = :binary.copy(<<0, 1, 2, 3, 255, 128, 64, 32>>, 131_072)
      slice = :binary.part(large, 123, 8193)
      assert @nif.echo_binary(slice) == slice
      :erlang.garbage_collect()
      assert @nif.echo_binary(large) == large
      assert @nif.echo_binary(slice) == slice
    end

    test "#{name}: abandoned and closed resources survive garbage collection" do
      Enum.each(1..2_000, fn index ->
        counter = @nif.counter_new(index)

        if rem(index, 2) == 0 do
          :ok = @nif.counter_close(counter)
        else
          assert {:ok, value} = @nif.counter_add(counter, 1)
          assert value == index + 1
        end
      end)

      :erlang.garbage_collect()
      counter = @nif.counter_new(7)
      assert {:ok, 8} = @nif.counter_add(counter, 1)
    end

    test "#{name}: raw calls with the wrong arity are rejected" do
      assert_raise UndefinedFunctionError, fn ->
        apply(@raw, :add, [1])
      end
    end
  end

  test "resource types from separate native modules are not interchangeable" do
    rust_counter = WalkingSkeletonRust.counter_new(1)
    zig_counter = WalkingSkeletonZig.counter_new(1)

    assert_raise ArgumentError, fn -> WalkingSkeletonZig.counter_add(rust_counter, 1) end
    assert_raise ArgumentError, fn -> WalkingSkeletonRust.counter_add(zig_counter, 1) end

    assert {:ok, 2} = WalkingSkeletonRust.counter_add(rust_counter, 1)
    assert {:ok, 2} = WalkingSkeletonZig.counter_add(zig_counter, 1)
  end
end
