defmodule RustlerTest.PathTest do
  use ExUnit.Case, async: true

  # `PathBuf::push` emits the platform separator (`\` on Windows) and Windows
  # root handling is ambiguous, so normalize the *result* to forward slashes
  # rather than normalizing the expectation.
  defp norm(path), do: String.replace(path, "\\", "/")

  test "appending a component to a relative path" do
    assert RustlerTest.append_to_path("some/dir", "file") |> norm() == "some/dir/file"
  end

  test "appending to an absolute path" do
    assert RustlerTest.append_to_path("/tmp", "x") |> norm() == "/tmp/x"
  end

  test "appending to root" do
    assert RustlerTest.append_to_path("/", "x") |> norm() == "/x"
  end

  test "trailing separator is normalized" do
    assert RustlerTest.append_to_path("dir/", "x") |> norm() == "dir/x"
  end

  test "appending to an empty path yields a relative path" do
    assert RustlerTest.append_to_path("", "x") |> norm() == "x"
  end

  test "roundtrip through decode" do
    path = RustlerTest.append_to_path("a/b", "c")
    # The returned PathBuf encodes as a UTF-8 string; feeding it back in
    # exercises the &Path decoder on a binary term.
    assert RustlerTest.append_to_path(path, "d") |> norm() == "a/b/c/d"
  end

  test "invalid UTF-8 input is rejected" do
    assert_raise ArgumentError, fn ->
      RustlerTest.append_to_path(<<0xFF, 0xFE>>, "x")
    end
  end

  test "non-binary input is rejected" do
    assert_raise ArgumentError, fn ->
      RustlerTest.append_to_path(42, "x")
    end
  end

  test "non-string component is rejected" do
    assert_raise ArgumentError, fn ->
      RustlerTest.append_to_path("dir", 42)
    end
  end
end
