defmodule RustlerTest.PathTest do
  use ExUnit.Case, async: true

  test "appending a component to a relative path" do
    assert RustlerTest.append_to_path("some/dir", "file") == "some/dir/file"
  end

  test "appending to an absolute path" do
    assert RustlerTest.append_to_path("/tmp", "x") == "/tmp/x"
  end

  test "appending to root" do
    assert RustlerTest.append_to_path("/", "x") == "/x"
  end

  test "trailing separator is normalized" do
    assert RustlerTest.append_to_path("dir/", "x") == "dir/x"
  end

  test "appending to an empty path yields a relative path" do
    assert RustlerTest.append_to_path("", "x") == "x"
  end

  test "roundtrip through decode" do
    path = RustlerTest.append_to_path("a/b", "c")
    # The returned PathBuf encodes as a UTF-8 string; feeding it back in
    # exercises the &Path decoder on a binary term.
    assert RustlerTest.append_to_path(path, "d") == Path.join(path, "d")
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
