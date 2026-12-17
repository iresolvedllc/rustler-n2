#!/usr/bin/env escript
%%! -noshell
-mode(compile).

%% nifgen_test: black-box CLI tests for interop/tools/nifgen.
%%
%% nifgen is tested by INVOKING IT AS A SUBPROCESS
%% (escript <repo>/interop/tools/nifgen ...), capturing the merged
%% stdout/stderr stream and the exit status, so the real CLI contract is what
%% is under test. Malformed contract/case fixtures are generated at runtime
%% into a temporary directory; no fixture files are checked in.
%%
%% Every negative test asserts a nonzero exit status AND the expected error
%% atom in the subprocess output. Positive tests assert exit 0, generated
%% file sets, manifest contents, determinism (byte-identical trees), and
%% check-mode detection of modified/deleted/extra files.
%%
%% Run from anywhere: escript interop/tools/nifgen_test.escript

main(_) ->
    TmpRoot = make_tmp_root(),
    write_base_fixtures(TmpRoot),
    Tests = tests(TmpRoot),
    Started = os:system_time(millisecond),
    io:format("nifgen_test: ~p tests against ~s~n", [length(Tests), nifgen_path()]),
    {Pass, Failures} = run_all(Tests, 0, []),
    Elapsed = (os:system_time(millisecond) - Started) / 1000,
    case Failures of
        [] ->
            del_dir_recursive(TmpRoot),
            io:format("~nAll ~p tests passed (~.1f s).~n", [Pass, Elapsed]),
            halt(0);
        _ ->
            io:format("~n~p of ~p tests FAILED (~.1f s). Artifacts kept in ~s~n",
                      [length(Failures), Pass + length(Failures), Elapsed, TmpRoot]),
            lists:foreach(fun({Name, Detail}) ->
                              io:format("  ~s: ~p~n", [Name, Detail])
                          end, lists:reverse(Failures)),
            halt(1)
    end.

run_all([{Name, Fun} | Rest], Pass, Failures) ->
    io:format("  ~s: ", [Name]),
    try
        Fun(),
        io:format("ok~n"),
        run_all(Rest, Pass + 1, Failures)
    catch
        Class:Reason:Stack ->
            Where = case Stack of
                        [{M, F, A, Info} | _] when is_map(Info) ->
                            {M, F, maps:get(file, Info, ""), maps:get(line, Info, 0)};
                        [{M, F, A} | _] -> {M, F};
                        _ -> []
                    end,
            io:format("FAILED~n"),
            run_all(Rest, Pass, [{Name, {Class, Reason, Where}} | Failures])
    end;
run_all([], Pass, Failures) -> {Pass, Failures}.

%% ------------------------------------------------------------------
%% Paths
%% ------------------------------------------------------------------

this_dir() ->
    filename:dirname(filename:absname(escript:script_name())).

nifgen_path() ->
    filename:join(this_dir(), "nifgen").

repo_root() ->
    filename:dirname(filename:dirname(this_dir())).

real_contract_path() ->
    filename:join([repo_root(), "interop", "contracts", "walking_skeleton.json"]).

real_cases_path() ->
    filename:join([repo_root(), "interop", "contracts", "walking_skeleton.cases.json"]).

make_tmp_root() ->
    TmpRoot = filename:join(["/tmp", "opencode",
                             "nifgen_test_" ++
                                 integer_to_list(erlang:unique_integer([positive]))]),
    ok = filelib:ensure_dir(filename:join(TmpRoot, "x")),
    TmpRoot.

test_dir(TmpRoot, Name) ->
    Dir = filename:join(TmpRoot, atom_to_list(Name)),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    Dir.

fixture_dir(TmpRoot) ->
    Dir = filename:join(TmpRoot, "fixtures"),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    Dir.

%% ------------------------------------------------------------------
%% Subprocess runner
%% ------------------------------------------------------------------

nifgen(Args) ->
    Port = open_port({spawn_executable, escript_executable()},
                     [{args, [nifgen_path() | Args]}, binary,
                      exit_status, stderr_to_stdout]),
    collect_port(Port, []).

escript_executable() ->
    case os:find_executable("escript") of
        false -> erlang:error(escript_not_found);
        Path -> Path
    end.

collect_port(Port, Acc) ->
    receive
        {Port, {data, Data}} -> collect_port(Port, [Data | Acc]);
        {Port, {exit_status, Code}} -> {Code, iolist_to_binary(lists:reverse(Acc))}
    end.

expect_success(Args) ->
    {Code, Output} = nifgen(Args),
    assert_eq(0, Code, {expected_exit_zero, clip(Output)}),
    Output.

expect_failure(Args, ExpectAtom) ->
    {Code, Output} = nifgen(Args),
    assert(Code =/= 0, {expected_nonzero_exit, ExpectAtom, clip(Output)}),
    AtomBin = atom_to_binary(ExpectAtom, utf8),
    assert(nomatch =/= binary:match(Output, [AtomBin]),
           {expected_error_atom_on_stderr, ExpectAtom, clip(Output)}),
    Output.

%% ------------------------------------------------------------------
%% Assertions
%% ------------------------------------------------------------------

assert(Condition, What) ->
    case Condition of
        true -> ok;
        false -> erlang:error({assert_failed, What})
    end.

assert_eq(Expected, Actual, What) ->
    case Expected =:= Actual of
        true -> ok;
        false -> erlang:error({assert_failed, What, {expected, Expected}, {actual, Actual}})
    end.

clip(Bin) when byte_size(Bin) > 400 ->
    [binary:part(Bin, 0, 400), <<" ...">>];
clip(Bin) -> Bin.

%% ------------------------------------------------------------------
%% Fixtures
%% ------------------------------------------------------------------

write_json(Path, Map) ->
    ok = filelib:ensure_dir(Path),
    ok = file:write_file(Path, unicode:characters_to_binary(json:encode(Map))),
    Path.

%% A minimal valid contract: one i64 -> {ok, i64} | {error, overflow} function.
base_contract() ->
    #{<<"schema">> => 1,
      <<"name">> => <<"fixture">>,
      <<"version">> => <<"0.1.0">>,
      <<"resources">> => [],
      <<"functions">> => [
          #{<<"name">> => <<"add">>,
            <<"args">> => [#{<<"name">> => <<"a">>, <<"type">> => <<"i64">>},
                           #{<<"name">> => <<"b">>, <<"type">> => <<"i64">>}],
            <<"returns">> => #{<<"result">> =>
                                   #{<<"ok">> => <<"i64">>, <<"error">> => [<<"overflow">>]}}}
      ]}.

base_cases() ->
    #{<<"schema">> => 1,
      <<"contract">> => <<"fixture">>,
      <<"cases">> => [
          #{<<"id">> => <<"add_ok">>, <<"function">> => <<"add">>,
            <<"args">> => [#{<<"i64">> => 1}, #{<<"i64">> => 2}],
            <<"expect">> => #{<<"ok">> => #{<<"i64">> => 3}}}
      ]}.

%% Extra valid corpus for the walking skeleton, used to test multi-file
%% generation. Ids do not collide with the checked-in corpus.
extra_walking_skeleton_cases() ->
    #{<<"schema">> => 1,
      <<"contract">> => <<"walking_skeleton">>,
      <<"cases">> => [
          #{<<"id">> => <<"extra_add_one">>, <<"function">> => <<"add">>,
            <<"args">> => [#{<<"i64">> => 40}, #{<<"i64">> => 2}],
            <<"expect">> => #{<<"ok">> => #{<<"i64">> => 42}}}
      ]}.

write_base_fixtures(TmpRoot) ->
    write_json(filename:join(fixture_dir(TmpRoot), "base_cases.json"), base_cases()),
    write_json(filename:join(fixture_dir(TmpRoot), "extra_walking_skeleton_cases.json"),
               extra_walking_skeleton_cases()).

%% Writes a mutated contract plus the shared base cases, runs generate, and
%% expects failure with the given error atom.
contract_negative(TmpRoot, TestName, Mutate, ExpectAtom) ->
    Dir = test_dir(TmpRoot, TestName),
    ContractPath = write_json(filename:join(Dir, "contract.json"),
                              Mutate(base_contract())),
    CasesPath = filename:join(fixture_dir(TmpRoot), "base_cases.json"),
    expect_failure(["generate", ContractPath, CasesPath,
                    "--backend", "rust", "--out", filename:join(Dir, "out")],
                   ExpectAtom).

%% Writes the shared base contract plus a mutated corpus, runs generate, and
%% expects failure with the given error atom.
cases_negative(TmpRoot, TestName, Mutate, ExpectAtom) ->
    Dir = test_dir(TmpRoot, TestName),
    CasesPath = write_json(filename:join(Dir, "cases.json"), Mutate(base_cases())),
    expect_failure(["generate", real_base_contract_path(TmpRoot), CasesPath,
                    "--backend", "rust", "--out", filename:join(Dir, "out")],
                   ExpectAtom).

real_base_contract_path(TmpRoot) ->
    Path = filename:join(fixture_dir(TmpRoot), "base_contract.json"),
    case filelib:is_file(Path) of
        true -> Path;
        false -> write_json(Path, base_contract())
    end.

%% ------------------------------------------------------------------
%% Tree fingerprints (determinism and check-mode helpers)
%% ------------------------------------------------------------------

del_dir_recursive(Root) ->
    case file:list_dir(Root) of
        {ok, Names} ->
            lists:foreach(fun(Name) ->
                              Path = filename:join(Root, Name),
                              case filelib:is_dir(Path) of
                                  true -> del_dir_recursive(Path);
                                  false -> ok = file:delete(Path)
                              end
                          end, Names);
        {error, enoent} -> ok
    end,
    ok = file:del_dir(Root).

rel_files(Root) ->
    case file:list_dir(Root) of
        {ok, Names} ->
            lists:flatmap(fun(Name) ->
                              Path = filename:join(Root, Name),
                              Rel = unicode:characters_to_binary(Name),
                              case filelib:is_dir(Path) of
                                  true -> [filename:join(Rel, F) || F <- rel_files(Path)];
                                  false -> [Rel]
                              end
                          end, Names);
        {error, enoent} -> []
    end.

tree_fingerprint(Dir) ->
    [begin
         {ok, Content} = file:read_file(filename:join(Dir, Rel)),
         {Rel, binary:encode_hex(crypto:hash(sha256, Content))}
     end || Rel <- lists:sort(rel_files(Dir))].

sha256_hex_file(Path) ->
    {ok, Bin} = file:read_file(Path),
    binary:encode_hex(crypto:hash(sha256, Bin), lowercase).

%% ------------------------------------------------------------------
%% Tests
%% ------------------------------------------------------------------

tests(TmpRoot) ->
    [
        %% -- contract validation negatives --------------------------
        {contract_bad_schema,
         fun() -> contract_negative(TmpRoot, contract_bad_schema,
                                    fun(C) -> C#{<<"schema">> => 2} end,
                                    unsupported_contract_schema) end},
        {contract_bad_name,
         fun() -> contract_negative(TmpRoot, contract_bad_name,
                                    fun(C) -> C#{<<"name">> => <<"Bad_Name">>} end,
                                    invalid_name) end},
        {contract_bad_version,
         fun() -> contract_negative(TmpRoot, contract_bad_version,
                                    fun(C) -> C#{<<"version">> => 7} end,
                                    invalid_binary) end},
        {contract_duplicate_function,
         fun() ->
             Add = hd(maps:get(<<"functions">>, base_contract())),
             contract_negative(TmpRoot, contract_duplicate_function,
                               fun(C) -> C#{<<"functions">> => [Add, Add]} end,
                               duplicate_function)
         end},
        {contract_duplicate_resource,
         fun() -> contract_negative(TmpRoot, contract_duplicate_resource,
                                    fun(C) -> C#{<<"resources">> => [<<"thing">>, <<"thing">>]} end,
                                    duplicate_resource) end},
        {contract_duplicate_name_arity,
         fun() ->
             %% Two functions with the same name and arity. Black-box behavior:
             %% the name-uniqueness check reports duplicate_function first,
             %% which is what the suite asserts.
             Add = hd(maps:get(<<"functions">>, base_contract())),
             contract_negative(TmpRoot, contract_duplicate_name_arity,
                               fun(C) -> C#{<<"functions">> => [Add, Add]} end,
                               duplicate_function)
         end},
        {contract_reserved_load,
         fun() -> contract_negative(TmpRoot, contract_reserved_load,
                                    fun(C) -> C#{<<"functions">> => [fn(<<"load">>)]} end,
                                    reserved_function_name_load) end},
        {contract_reserved_ensure_loaded,
         fun() -> contract_negative(TmpRoot, contract_reserved_ensure_loaded,
                                    fun(C) -> C#{<<"functions">> => [fn(<<"ensure_loaded">>)]} end,
                                    reserved_function_name_ensure_loaded) end},
        {contract_reserved_load_info,
         fun() -> contract_negative(TmpRoot, contract_reserved_load_info,
                                    fun(C) -> C#{<<"functions">> => [fn(<<"load_info">>)]} end,
                                    reserved_function_name_load_info) end},
        {contract_reserved_nifgen_prefix,
         fun() -> contract_negative(TmpRoot, contract_reserved_nifgen_prefix,
                                    fun(C) -> C#{<<"functions">> => [fn(<<"nifgen_helper">>)]} end,
                                    reserved_function_name_prefix_nifgen) end},
        {contract_reserved_word,
         fun() ->
             %% "case" is reserved in Erlang; Elixir/Gleam words are in the
             %% same list, so any cross-language keyword is rejected.
             contract_negative(TmpRoot, contract_reserved_word,
                               fun(C) -> C#{<<"functions">> => [fn(<<"case">>)]} end,
                               reserved_word)
         end},
        {contract_too_many_args,
         fun() ->
             Args = [#{<<"name">> => arg_name(N), <<"type">> => <<"i64">>}
                     || N <- lists:seq(1, 256)],
             contract_negative(TmpRoot, contract_too_many_args,
                               fun(C) -> C#{<<"functions">> =>
                                                [#{<<"name">> => <<"wide">>,
                                                   <<"args">> => Args,
                                                   <<"returns">> => <<"i64">>}]} end,
                               too_many_args)
         end},
        {contract_invalid_schedule,
         fun() -> contract_negative(TmpRoot, contract_invalid_schedule,
                                    fun(C) -> C#{<<"functions">> =>
                                                    [#{<<"name">> => <<"wait">>,
                                                       <<"schedule">> => <<"dirty_sleep">>,
                                                       <<"args">> => [],
                                                       <<"returns">> => <<"unit">>}]} end,
                                    invalid_schedule) end},
        {contract_unknown_arg_type,
         fun() -> contract_negative(TmpRoot, contract_unknown_arg_type,
                                    fun(C) -> C#{<<"functions">> =>
                                                    [#{<<"name">> => <<"wide">>,
                                                       <<"args">> => [#{<<"name">> => <<"a">>,
                                                                       <<"type">> => <<"u64">>}],
                                                       <<"returns">> => <<"i64">>}]} end,
                                    unsupported_type) end},
        {contract_unit_as_arg,
         fun() -> contract_negative(TmpRoot, contract_unit_as_arg,
                                    fun(C) -> C#{<<"functions">> =>
                                                    [#{<<"name">> => <<"wide">>,
                                                       <<"args">> => [#{<<"name">> => <<"a">>,
                                                                       <<"type">> => <<"unit">>}],
                                                       <<"returns">> => <<"i64">>}]} end,
                                    unit_not_valid_as_argument) end},
        {contract_empty_error_list,
         fun() -> contract_negative(TmpRoot, contract_empty_error_list,
                                    fun(C) -> C#{<<"functions">> =>
                                                    [fn_result(<<"add">>, [])]} end,
                                    result_errors_must_be_a_nonempty_list) end},
        {contract_duplicate_error,
         fun() -> contract_negative(TmpRoot, contract_duplicate_error,
                                    fun(C) -> C#{<<"functions">> =>
                                                    [fn_result(<<"add">>, [<<"overflow">>, <<"overflow">>])]} end,
                                    duplicate_error) end},
        {contract_gleam_name_collision,
         fun() ->
             %% Resource "foo_error" becomes the Gleam type FooError, which
             %% collides with function "foo"'s error type FooError.
             contract_negative(TmpRoot, contract_gleam_name_collision,
                               fun(C) -> C#{<<"resources">> => [<<"foo_error">>],
                                            <<"functions">> => [fn_result(<<"foo">>, [<<"bar">>])]} end,
                               duplicate_gleam_type_name)
         end},

        %% -- case corpus validation negatives ------------------------
        {cases_contract_mismatch,
         fun() -> cases_negative(TmpRoot, cases_contract_mismatch,
                                 fun(D) -> D#{<<"contract">> => <<"other_contract">>} end,
                                 cases_contract_mismatch) end},
        {cases_duplicate_case_id,
         fun() ->
             cases_negative(TmpRoot, cases_duplicate_case_id,
                            fun(D) -> D#{<<"cases">> =>
                                            [call_case(<<"dup">>), call_case(<<"dup">>)]} end,
                            duplicate_case_id)
         end},
        {cases_invalid_via,
         fun() ->
             cases_negative(TmpRoot, cases_invalid_via,
                            fun(D) -> D#{<<"cases">> =>
                                            [maps:put(<<"via">>, <<"naked">>, call_case(<<"via_bad">>))]} end,
                            invalid_via)
         end},
        {cases_invalid_kind,
         fun() ->
             cases_negative(TmpRoot, cases_invalid_kind,
                            fun(D) -> D#{<<"cases">> =>
                                            [maps:put(<<"kind">>, <<"macro">>, call_case(<<"kind_bad">>))]} end,
                            invalid_case_kind)
         end},
        {cases_wrong_arity,
         fun() ->
             cases_negative(TmpRoot, cases_wrong_arity,
                            fun(D) -> D#{<<"cases">> =>
                                            [#{<<"id">> => <<"arity_bad">>,
                                               <<"function">> => <<"add">>,
                                               <<"args">> => [#{<<"i64">> => 1}],
                                               <<"expect">> => #{<<"ok">> => #{<<"i64">> => 2}}}]} end,
                            wrong_arity)
         end},
        {cases_capture_non_resource,
         fun() ->
             cases_negative(TmpRoot, cases_capture_non_resource,
                            fun(D) -> D#{<<"cases">> =>
                                            [#{<<"id">> => <<"capture_bad">>,
                                               <<"kind">> => <<"script">>,
                                               <<"steps">> =>
                                                   [#{<<"capture">> => <<"c">>,
                                                      <<"function">> => <<"add">>,
                                                      <<"args">> => [#{<<"i64">> => 1},
                                                                     #{<<"i64">> => 2}]}]}]} end,
                            capture_must_be_resource)
         end},
        {cases_step_needs_capture_or_expect,
         fun() ->
             cases_negative(TmpRoot, cases_step_needs_capture_or_expect,
                            fun(D) -> D#{<<"cases">> =>
                                            [#{<<"id">> => <<"bare_step">>,
                                               <<"kind">> => <<"script">>,
                                               <<"steps">> =>
                                                   [#{<<"function">> => <<"add">>,
                                                      <<"args">> => [#{<<"i64">> => 1},
                                                                     #{<<"i64">> => 2}]}]}]} end,
                            step_needs_capture_or_expect)
         end},
        {cases_expectation_type_mismatch,
         fun() ->
             cases_negative(TmpRoot, cases_expectation_type_mismatch,
                            fun(D) -> D#{<<"cases">> =>
                                            [#{<<"id">> => <<"expect_bad">>,
                                               <<"function">> => <<"add">>,
                                               <<"args">> => [#{<<"i64">> => 1}, #{<<"i64">> => 2}],
                                               <<"expect">> => #{<<"ok">> => #{<<"binary_b64">> => <<>>}}}]} end,
                            expectation_does_not_match_return_type)
         end},
        {cases_invalid_base64,
         fun() ->
             cases_negative(TmpRoot, cases_invalid_base64,
                            fun(D) -> D#{<<"cases">> =>
                                            [#{<<"id">> => <<"b64_bad">>,
                                               <<"function">> => <<"add">>,
                                               <<"args">> => [#{<<"binary_b64">> => <<"!!!">>},
                                                              #{<<"i64">> => 1}],
                                               <<"expect">> => #{<<"ok">> => #{<<"i64">> => 2}}}]} end,
                            invalid_base64)
         end},
        {cases_raw_mismatched_args_pass,
         fun() ->
             %% Raw cases may pass mismatched payload types: native validation
             %% is exercised at runtime, so generation must succeed.
             Dir = test_dir(TmpRoot, cases_raw_mismatched_args_pass),
             Base = base_cases(),
             CasesPath = write_json(filename:join(Dir, "cases.json"),
                                    Base#{
                                      <<"cases">> =>
                                          [#{<<"id">> => <<"raw_mismatch">>,
                                             <<"via">> => <<"raw">>,
                                             <<"function">> => <<"add">>,
                                             <<"args">> => [#{<<"binary_b64">> => <<"MQ==">>},
                                                            #{<<"i64">> => 1}],
                                             <<"expect">> => #{<<"raises">> => <<"badarg">>}}]}),
             expect_success(["generate", real_base_contract_path(TmpRoot), CasesPath,
                             "--backend", "rust", "--out", filename:join(Dir, "out")])
         end},
        {cases_wrapper_wrong_typed_arg,
         fun() ->
             cases_negative(TmpRoot, cases_wrapper_wrong_typed_arg,
                            fun(D) -> D#{<<"cases">> =>
                                            [#{<<"id">> => <<"wrapper_bad">>,
                                               <<"function">> => <<"add">>,
                                               <<"args">> => [#{<<"binary_b64">> => <<"MQ==">>},
                                                              #{<<"i64">> => 1}],
                                               <<"expect">> => #{<<"ok">> => #{<<"i64">> => 2}}}]} end,
                            argument_does_not_match_contract)
         end},

        %% -- CLI handling --------------------------------------------
        {cli_missing_cases_input,
         fun() ->
             Dir = test_dir(TmpRoot, cli_missing_cases_input),
             expect_failure(["generate", real_base_contract_path(TmpRoot),
                             "--backend", "rust", "--out", filename:join(Dir, "out")],
                            missing_cases_input)
         end},
        {cli_cross_file_duplicate_case_id,
         fun() ->
             Dir = test_dir(TmpRoot, cli_cross_file_duplicate_case_id),
             Other = write_json(filename:join(Dir, "other_cases.json"),
                                #{<<"schema">> => 1,
                                  <<"contract">> => <<"fixture">>,
                                  <<"cases">> => [call_case(<<"add_ok">>)]}),
             expect_failure(["generate", real_base_contract_path(TmpRoot),
                             filename:join(fixture_dir(TmpRoot), "base_cases.json"),
                             "--cases", Other, "--backend", "rust",
                             "--out", filename:join(Dir, "out")],
                            duplicate_case_id)
         end},
        {cli_missing_cases_file,
         fun() ->
             Dir = test_dir(TmpRoot, cli_missing_cases_file),
             expect_failure(["generate", real_base_contract_path(TmpRoot),
                             filename:join(fixture_dir(TmpRoot), "base_cases.json"),
                             "--cases", filename:join(Dir, "does_not_exist.json"),
                             "--backend", "rust", "--out", filename:join(Dir, "out")],
                            cases_file_not_readable)
         end},
        {cli_usage_on_bad_args,
         fun() ->
             {Code, Output} = nifgen(["generate"]),
             assert(Code =/= 0, {expected_nonzero_exit, usage, clip(Output)}),
             assert(nomatch =/= binary:match(Output, [<<"usage: nifgen">>]),
                    {expected_usage_text, clip(Output)})
         end},

        %% -- positive: real contract, single positional CASES ---------
        {generate_rust_files_and_manifest,
         fun() -> generate_and_check_manifest(TmpRoot, generate_rust_files_and_manifest,
                                              "rust", [real_cases_path()]) end},
        {generate_zig_files_and_manifest,
         fun() -> generate_and_check_manifest(TmpRoot, generate_zig_files_and_manifest,
                                              "zig", [real_cases_path()]) end},

        %% -- positive: multi-file corpus merging ----------------------
        {generate_multi_file_manifest_records_hashes,
         fun() ->
             Dir = test_dir(TmpRoot, generate_multi_file_manifest_records_hashes),
             Out = filename:join(Dir, "out"),
             ExtraPath = filename:join(fixture_dir(TmpRoot), "extra_walking_skeleton_cases.json"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--cases", ExtraPath, "--backend", "zig", "--out", Out]),
             {ok, ManifestBin} = file:read_file(filename:join(Out, "manifest.json")),
             Manifest = json:decode(ManifestBin),
             H1 = sha256_hex_file(real_cases_path()),
             H2 = sha256_hex_file(ExtraPath),
             assert_eq([H1, H2], maps:get(<<"cases_sha256s">>, Manifest),
                       manifest_records_per_file_hashes),
             {ok, B1} = file:read_file(real_cases_path()),
             {ok, B2} = file:read_file(ExtraPath),
             Combined = binary:encode_hex(crypto:hash(sha256, [B1, B2]), lowercase),
             assert_eq(Combined, maps:get(<<"cases_sha256">>, Manifest),
                       manifest_combined_hash),
             {ok, ErlTest} = file:read_file(
                 filename:join(Out, "erlang_test/walking_skeleton_zig_conformance_tests.erl")),
             assert(nomatch =/= binary:match(ErlTest, [<<"extra_add_one_test">>]),
                    merged_case_in_erlang_tests),
             {ok, GleamTest} = file:read_file(
                 filename:join(Out, "gleam/walking_skeleton_zig_conformance_test.gleam")),
             assert(nomatch =/= binary:match(GleamTest, [<<"extra_add_one_test">>]),
                    merged_case_in_gleam_tests)
         end},

        %% -- determinism ----------------------------------------------
        {generate_deterministic_single_file,
         fun() ->
             A = filename:join(test_dir(TmpRoot, generate_deterministic_single_file), "a"),
             B = filename:join(test_dir(TmpRoot, generate_deterministic_single_file), "b"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", A]),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", B]),
             assert_eq(tree_fingerprint(A), tree_fingerprint(B), trees_byte_identical)
         end},
        {generate_deterministic_multi_file,
         fun() ->
             ExtraPath = filename:join(fixture_dir(TmpRoot), "extra_walking_skeleton_cases.json"),
             Base = test_dir(TmpRoot, generate_deterministic_multi_file),
             A = filename:join(Base, "a"),
             B = filename:join(Base, "b"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--cases", ExtraPath, "--backend", "zig", "--out", A]),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--cases", ExtraPath, "--backend", "zig", "--out", B]),
             assert_eq(tree_fingerprint(A), tree_fingerprint(B), trees_byte_identical)
         end},

        %% -- check mode ------------------------------------------------
        {check_fresh_single_file,
         fun() ->
             Dir = test_dir(TmpRoot, check_fresh_single_file),
             Out = filename:join(Dir, "out"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", Out]),
             expect_success(["check", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", Out])
         end},
        {check_fresh_multi_file,
         fun() ->
             Dir = test_dir(TmpRoot, check_fresh_multi_file),
             Out = filename:join(Dir, "out"),
             ExtraPath = filename:join(fixture_dir(TmpRoot), "extra_walking_skeleton_cases.json"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--cases", ExtraPath, "--backend", "zig", "--out", Out]),
             expect_success(["check", real_contract_path(), real_cases_path(),
                             "--cases", ExtraPath, "--backend", "zig", "--out", Out])
         end},
        {check_detects_modified,
         fun() ->
             Dir = test_dir(TmpRoot, check_detects_modified),
             Out = filename:join(Dir, "out"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", Out]),
             File = filename:join(Out, "erlang/walking_skeleton_rust.erl"),
             {ok, Content} = file:read_file(File),
             ok = file:write_file(File, [Content, "%% modified by nifgen_test\n"]),
             expect_failure(["check", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", Out],
                            generated_files_out_of_date)
         end},
        {check_detects_deleted,
         fun() ->
             Dir = test_dir(TmpRoot, check_detects_deleted),
             Out = filename:join(Dir, "out"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--backend", "zig", "--out", Out]),
             ok = file:delete(filename:join(Out, "native/adapter.zig")),
             expect_failure(["check", real_contract_path(), real_cases_path(),
                             "--backend", "zig", "--out", Out],
                            generated_files_out_of_date)
         end},
        {check_detects_extra,
         fun() ->
             Dir = test_dir(TmpRoot, check_detects_extra),
             Out = filename:join(Dir, "out"),
             expect_success(["generate", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", Out]),
             ok = file:write_file(filename:join(Out, "extra.txt"), <<"stray">>),
             expect_failure(["check", real_contract_path(), real_cases_path(),
                             "--backend", "rust", "--out", Out],
                            generated_files_out_of_date)
         end}
    ].

%% Generates for the real contract with an arbitrary cases-file list and
%% asserts the manifest contents and the on-disk file set.
generate_and_check_manifest(TmpRoot, TestName, Backend, CasesPaths) ->
    Dir = test_dir(TmpRoot, TestName),
    Out = filename:join(Dir, "out"),
    Args = ["generate", real_contract_path() | CasesPaths]
        ++ ["--backend", Backend, "--out", Out],
    expect_success(Args),
    {ok, ManifestBin} = file:read_file(filename:join(Out, "manifest.json")),
    Manifest = json:decode(ManifestBin),
    assert_eq(<<"walking_skeleton">>, maps:get(<<"contract">>, Manifest), manifest_contract),
    assert_eq(<<"0.1.0">>, maps:get(<<"version">>, Manifest), manifest_version),
    assert_eq(list_to_binary(Backend), maps:get(<<"backend">>, Manifest), manifest_backend),
    assert_eq(sha256_hex_file(real_contract_path()),
              maps:get(<<"contract_sha256">>, Manifest), manifest_contract_hash),
    assert_eq(sha256_hex_file(real_cases_path()),
              maps:get(<<"cases_sha256">>, Manifest), manifest_cases_hash),
    assert_eq([sha256_hex_file(real_cases_path())],
              maps:get(<<"cases_sha256s">>, Manifest), manifest_cases_sha256s),
    Expected = [<<"manifest.json">> | maps:get(<<"files">>, Manifest)],
    lists:foreach(fun(Rel) ->
                      Path = filename:join(Out, Rel),
                      {ok, Content} = file:read_file(Path),
                      assert(byte_size(Content) > 0, {empty_file, Rel})
                  end, Expected),
    assert_eq(lists:sort(Expected), lists:sort(rel_files(Out)),
              file_set_matches_manifest).

%% ------------------------------------------------------------------
%% Fixture helpers
%% ------------------------------------------------------------------

fn(Name) ->
    #{<<"name">> => Name, <<"args">> => [], <<"returns">> => <<"i64">>}.

fn_result(Name, Errors) ->
    #{<<"name">> => Name,
      <<"args">> => [#{<<"name">> => <<"a">>, <<"type">> => <<"i64">>}],
      <<"returns">> => #{<<"result">> =>
                             #{<<"ok">> => <<"i64">>, <<"error">> => Errors}}}.

call_case(Id) ->
    #{<<"id">> => Id, <<"function">> => <<"add">>,
      <<"args">> => [#{<<"i64">> => 1}, #{<<"i64">> => 2}],
      <<"expect">> => #{<<"ok">> => #{<<"i64">> => 3}}}.

arg_name(N) ->
    <<"a", (integer_to_binary(N))/binary>>.
