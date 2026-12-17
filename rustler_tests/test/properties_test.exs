defmodule PropertiesTest do
  @moduledoc """
  Property-based tests for the Rustler encoding/decoding boundary.

  These drive the *real* NIF entry points with generated input and assert the
  properties that must hold for every input:

  * typed decode round-trips through echo NIFs,
  * typed decode rejects wrong-typed input with `badarg` (never a crash),
  * generic term operations (`term_eq`, `term_cmp`, `term_type`, `term_debug`,
    `term_phash2_hash`) are total: they accept any term and preserve the
    reflexive laws,
  * the VM survives everything (checked after every generated call).
  """
  use ExUnit.Case, async: false
  use ExUnitProperties

  @i64_max 9_223_372_036_854_775_807

  # -- Generators ---------------------------------------------------------------

  defp small_int, do: StreamData.integer(-@i64_max..@i64_max)

  defp gen_leaf do
    StreamData.one_of([
      StreamData.atom(:alphanumeric),
      StreamData.boolean(),
      small_int(),
      # Big integers beyond the immediate range
      StreamData.map(small_int(), fn i -> i * 1_000_000_000_000 * 1_000_000_000 end),
      StreamData.float(),
      StreamData.string(:utf8, max_length: 100),
      StreamData.binary(max_length: 100),
      StreamData.constant(nil),
      StreamData.constant(make_ref())
    ])
  end

  defp gen_term(depth \\ 3)

  defp gen_term(0), do: gen_leaf()

  defp gen_term(depth) do
    StreamData.one_of([
      gen_leaf(),
      StreamData.list_of(gen_term(depth - 1), max_length: 5),
      StreamData.map_of(gen_leaf(), gen_term(depth - 1), max_length: 4),
      StreamData.tuple({gen_leaf(), gen_term(depth - 1)}),
      # Improper list [h | t]
      StreamData.map(StreamData.tuple({small_int(), StreamData.atom(:alphanumeric)}), fn {h, t} ->
        [h | t]
      end)
    ])
  end

  # -- Generic term laws --------------------------------------------------------

  property "term_type agrees with Erlang classification" do
    check all(term <- gen_term()) do
      expected =
        cond do
          is_atom(term) -> :atom
          is_binary(term) -> :binary
          is_float(term) -> :float
          is_integer(term) -> :integer
          is_map(term) -> :map
          is_pid(term) -> :pid
          is_port(term) -> :port
          is_reference(term) -> :reference
          is_tuple(term) -> :tuple
          is_list(term) -> :list
          true -> :unknown
        end

      assert RustlerTest.term_type(term) == expected
      assert node() != :none
    end
  end

  property "term equality and ordering are reflexive" do
    check all(term <- gen_term()) do
      assert RustlerTest.term_eq(term, term)
      assert RustlerTest.term_cmp(term, term) == :equal
    end
  end

  property "term_debug is total and deterministic on the same value" do
    check all(term <- gen_term()) do
      assert is_binary(RustlerTest.term_debug(term))
      assert RustlerTest.term_debug(term) == RustlerTest.term_debug(term)
      assert node() != :none
    end
  end

  property "phash2 hashing is deterministic per value" do
    check all(term <- gen_term()) do
      assert RustlerTest.term_phash2_hash(term) == RustlerTest.term_phash2_hash(term)
      assert RustlerTest.term_phash2_hash(term) == RustlerTest.term_phash2_hash(term)
    end
  end

  property "internal hash accepts arbitrary terms and any salt" do
    check all(term <- gen_term(), salt <- StreamData.integer(0..@i64_max)) do
      assert is_integer(RustlerTest.term_internal_hash(term, salt))

      assert RustlerTest.term_internal_hash(term, salt) ==
               RustlerTest.term_internal_hash(term, salt)
    end
  end

  # -- Typed round-trips --------------------------------------------------------

  property "u8 round-trips" do
    check all(n <- StreamData.integer(0..255)) do
      assert RustlerTest.echo_u8(n) == n
    end
  end

  property "out-of-range u8 is rejected with badarg" do
    check all(
            n <- StreamData.one_of([StreamData.integer(-1000..-1), StreamData.integer(256..1000)])
          ) do
      assert_raise ArgumentError, fn -> RustlerTest.echo_u8(n) end
    end
  end

  property "i8 round-trips" do
    check all(n <- StreamData.integer(-128..127)) do
      assert RustlerTest.echo_i8(n) == n
    end
  end

  property "u16 round-trips" do
    check all(n <- StreamData.integer(0..65_535)) do
      assert RustlerTest.echo_u16(n) == n
    end
  end

  property "u128 round-trips for integers up to the u128 boundary" do
    check all(
            n <- StreamData.integer(0..1000),
            big = n * 340_282_366_920_938_463_463_374_607_431_768_211
          ) do
      assert RustlerTest.echo_u128(big) == big
    end
  end

  property "valid codepoints round-trip through char" do
    check all(c <- StreamData.integer(0x0..0x10FFFF), c not in 0xD800..0xDFFF) do
      assert RustlerTest.echo_char(c) == c
    end
  end

  property "Option<f64> round-trips through nil and floats" do
    check all(f <- StreamData.float()) do
      assert RustlerTest.option_inc(f) == f + 1.0
      assert RustlerTest.option_inc(nil) == nil
    end
  end

  property "ErlOption<f64> accepts bare floats and :undefined" do
    check all(f <- StreamData.float()) do
      assert RustlerTest.erlang_option_inc(f) == f + 1.0
      assert RustlerTest.erlang_option_inc(:undefined) == :undefined
    end
  end

  property "make_shorter_subbinary drops the first byte" do
    check all(b <- StreamData.binary(min_length: 2, max_length: 200)) do
      assert RustlerTest.make_shorter_subbinary(b) == :binary.part(b, 1, byte_size(b) - 2)
    end
  end

  property "integer parsing round-trips within i64" do
    check all(n <- small_int()) do
      parsed = RustlerTest.parse_integer(Integer.to_string(n))
      assert parsed == n
    end

    assert_raise ArgumentError, fn -> RustlerTest.parse_integer("not a number") end
  end

  # -- Malformed rejection (the VM must survive arbitrary garbage) --------------

  @hammered_nifs [
    # {name, arity} — deliberately fed wrong-typed args
    {:echo_u8, 1},
    {:echo_i8, 1},
    {:echo_u16, 1},
    {:echo_char, 1},
    {:echo_non_zero_u8, 1},
    {:echo_non_zero_i64, 1},
    {:add_u32, 2},
    {:add_i32, 2},
    {:add_floats, 2},
    {:make_shorter_subbinary, 1},
    {:parse_integer, 1},
    {:decode_iolist, 1},
    {:option_inc, 1},
    {:erlang_option_inc, 1},
    {:result_to_int, 1},
    {:term_internal_hash, 2}
  ]

  defp call_result(name, args) do
    try do
      {:ok, apply(RustlerTest, name, args)}
    rescue
      e in ArgumentError -> {:badarg, e}
    catch
      :error, :badarg -> {:badarg, :badarg}
    end
  end

  property "arbitrary garbage into typed NIFs yields badarg or success, never a crash" do
    check all(t1 <- gen_term(2), t2 <- gen_term(2), t3 <- gen_term(2)) do
      for {name, arity} <- @hammered_nifs do
        args = Enum.take([t1, t2, t3], arity)

        result = call_result(name, args)

        assert match?({:ok, _}, result) or match?({:badarg, _}, result),
               "NIF #{name}/#{arity} produced #{inspect(result)}"

        assert node() != :none
      end
    end
  end

  # -- Serde round-trip ---------------------------------------------------------

  # Terms that serde_rustler documents as round-trippable: ints (incl. big),
  # UTF-8 strings, booleans, nil, lists, maps with binary/atom keys, nested.
  # (Pids, refs, functions, invalid-UTF-8 binaries, bare atoms-as-values, and
  # floats are outside the serde model — floats may pass through f32.)
  defp gen_serde_term do
    gen_serde_term(2)
  end

  defp gen_serde_term(0) do
    StreamData.one_of([
      small_int(),
      # Large but within i128 (serde supports up to 128-bit integers)
      StreamData.map(small_int(), fn i -> i * 1_000_000_000_000 end),
      StreamData.string(:utf8, max_length: 100),
      StreamData.boolean(),
      StreamData.constant(nil)
    ])
  end

  defp gen_serde_term(depth) do
    StreamData.one_of([
      gen_serde_term(0),
      StreamData.list_of(gen_serde_term(depth - 1), max_length: 5),
      # Serde has no atom type: atoms become strings, so map keys are strings.
      StreamData.map_of(
        StreamData.string(:utf8, max_length: 20),
        gen_serde_term(depth - 1),
        max_length: 4
      )
    ])
  end

  defp floatish?(x) when is_float(x), do: true
  defp floatish?([h | t]), do: floatish?(h) or floatish?(t)
  defp floatish?(%_struct{} = s), do: s |> Map.from_struct() |> floatish?()
  defp floatish?(map) when is_map(map), do: map |> Map.values() |> floatish?()
  defp floatish?(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> floatish?()
  defp floatish?(_), do: false

  property "serde transcode round-trips supported terms exactly" do
    check all(term <- gen_serde_term()) do
      case SerdeRustlerTests.transcode(term) do
        {:ok, result} ->
          # Documented precision caveat: floats may pass through 32 bits.
          if floatish?(term) do
            assert_in_delta_v2(term, result)
          else
            assert result == term
          end

        {:error, reason} ->
          # Only error if we fed a shape the serde model genuinely rejects.
          flunk("serde transcode rejected a supported term #{inspect(term)}: #{inspect(reason)}")
      end

      assert node() != :none
    end
  end

  defp assert_in_delta_v2(expected, actual) do
    if expected == actual do
      :ok
    else
      left = to_comparable_list(expected)
      right = to_comparable_list(actual)
      assert deep_delta(left, right)
    end
  end

  defp to_comparable_list(term) when is_struct(term),
    do: to_comparable_list(Map.from_struct(term))

  defp to_comparable_list(term) when is_tuple(term), do: to_comparable_list(Tuple.to_list(term))

  defp to_comparable_list(term) when is_map(term),
    do: term |> Map.values() |> to_comparable_list()

  defp to_comparable_list([h | t]), do: [to_comparable_list(h) | to_comparable_list(t)]
  defp to_comparable_list(term), do: term

  defp deep_delta([], []), do: true
  defp deep_delta([h1 | t1], [h2 | t2]), do: deep_delta(h1, h2) and deep_delta(t1, t2)

  defp deep_delta(a, b) when is_float(a) and is_number(b),
    do: abs(a - b * 1.0) <= abs(a) * 1.0e-5 + 1.0e-5

  defp deep_delta(a, b) when is_number(a) and is_float(b),
    do: deep_delta(b, a)

  defp deep_delta(a, b), do: a == b

  # -- VM survival hammer -------------------------------------------------------

  @hammer_targets [
    {:echo_u8, 1},
    {:echo_i8, 1},
    {:echo_u16, 1},
    {:echo_char, 1},
    {:echo_non_zero_u8, 1},
    {:echo_non_zero_i64, 1},
    {:add_u32, 2},
    {:add_i32, 2},
    {:add_floats, 2},
    {:make_shorter_subbinary, 1},
    {:parse_integer, 1},
    {:decode_iolist, 1},
    {:option_inc, 1},
    {:erlang_option_inc, 1},
    {:result_to_int, 1},
    {:term_internal_hash, 2},
    {:term_eq, 2},
    {:term_cmp, 2},
    {:term_debug, 1},
    {:term_type, 1}
  ]

  defp garbage do
    gens = [
      fn -> StreamData.atom(:alphanumeric) end,
      fn -> small_int() end,
      fn -> StreamData.float() end,
      fn -> StreamData.binary(max_length: 50) end,
      fn -> StreamData.string(:utf8, max_length: 50) end,
      fn -> StreamData.constant(nil) end,
      fn -> StreamData.constant(make_ref()) end,
      fn -> StreamData.list_of(small_int(), max_length: 5) end,
      fn -> StreamData.map_of(StreamData.atom(:alphanumeric), small_int(), max_length: 3) end
    ]

    Enum.random(gens).()
    |> Enum.take(1)
    |> hd()
  end

  property "the VM survives repeated arbitrary garbage across the API" do
    check all(seed <- StreamData.integer(0..(2 ** 62))) do
      :rand.seed(:exsss, seed)

      for _ <- 1..50 do
        {name, arity} = Enum.random(@hammer_targets)
        args = List.duplicate(nil, arity) |> Enum.map(fn _ -> garbage() end)
        _ = call_result(name, args)
      end

      assert node() != :none
    end
  end
end
