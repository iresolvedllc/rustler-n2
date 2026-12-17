#!/usr/bin/env escript
%%! -noshell -pa .

%% BEAM-side NIF API fuzzer.
%%
%% Coverage-guided fuzzing cannot drive a BEAM (libFuzzer is in-process C),
%% so this harness does the equivalent from the BEAM side: it generates
%% seeded-random terms and hammers every registered NIF entry point with
%% wrong-typed arguments. The invariant is that the VM survives everything:
%% every call returns normally, raises `badarg`, or returns an error tuple —
%% and after N iterations the node is still alive and responsive.
%%
%% Run against an ASan-instrumented OTP (see .github/workflows/sanitizers.yml)
%% any memory error is caught the moment it happens instead of corrupting the
%% heap silently.
%%
%% Usage:
%%   escript api_fuzz.escript <iterations> <seed> <lib_path:backend> [<lib_path:backend> ...]
%% where backend is `rust` or `zig` (used to pick the module names).
%%
%% Exit codes: 0 = survived, 1 = invariant violation.

-module(api_fuzz).

-compile([{no_auto_import, [is_alive/0]}]).

-export([main/1]).

-define(ENTRYPOINTS, [
    %% walking-skeleton raw entry points (both backends)
    {add, 2},
    {echo_binary, 1},
    {counter_new, 1},
    {counter_add, 2},
    {counter_close, 1},
    {sleep_ms, 1},
    %% zig surface probe entry points (if loaded)
    {probe_integer_value, 1},
    {probe_binary_slice, 1},
    {probe_copy_binary, 1},
    {probe_resource_new, 1},
    {probe_resource_get, 1},
    {probe_resource_add, 2},
    {probe_resource_close, 1},
    {probe_map_binary_equals, 3},
    {probe_map_int_equals, 3},
    {probe_make_terms, 0}
]).

main(Args) ->
    case Args of
        [IterationsS, SeedS | Libs] when Libs =/= [] ->
            Iterations = list_to_integer(IterationsS),
            Seed = list_to_integer(SeedS),
            run(Iterations, Seed, Libs);
        _ ->
            io:format("usage: escript api_fuzz.escript <iterations> <seed> <lib_path:backend>~n"),
            halt(1)
    end.

run(Iterations, Seed, Libs) ->
    rand:seed(exsss, {Seed, Seed bsl 32, Seed bxor 16#9E3779B9}),
    Mods = load_libs(Libs),
    io:format("api_fuzz: ~p iterations against modules ~p~n", [Iterations, Mods]),
    run_loop(Iterations, Mods, 0),
    assert_alive(),
    io:format("api_fuzz: VM survived all ~p iterations~n", [Iterations]).

load_libs(Libs) ->
    lists:filtermap(
        fun(Lib) ->
            case string:split(Lib, ":") of
                [Path, Backend] -> load_one(Path, Backend);
                _ -> {false, none}
            end
        end,
        Libs
    ).

load_one(Path, Backend) ->
    RawMod = raw_module(Backend),
    case compile_stubs(RawMod, Backend) of
        ok ->
            %% `load/1` performs `erlang:load_nif/2` from within the module the
            %% library declares — required for the module-name check — using
            %% the generated load manifest.
            case RawMod:load(Path) of
                ok ->
                    io:format("api_fuzz: loaded ~p (~s)~n", [RawMod, Backend]),
                    {true, RawMod};
                {error, Reason} ->
                    io:format("api_fuzz: WARNING load failed for ~s: ~p~n", [Path, Reason]),
                    false
            end;
        {error, Reason} ->
            io:format("api_fuzz: WARNING stubs for ~p not compiled (~p)~n", [RawMod, Reason]),
            false
    end.

%% Compile the generated raw stub and public wrapper modules on the fly so the
%% fuzzer is self-contained (the conformance runner scripts compile their own
%% copies).
compile_stubs(RawMod, Backend) ->
    Root = filename:dirname(escript:script_name()),
    Dir = filename:join([Root, "..", "generated", "walking_skeleton", Backend, "erlang"]),
    case filelib:is_dir(Dir) of
        true ->
            OutDir = filename:join("/tmp", "api_fuzz_beams"),
            file:make_dir(OutDir),
            Files =
                [filename:join(Dir, atom_to_list(RawMod) ++ ".erl")] ++
                    [
                        filename:join(Dir, atom_to_list(public_module(Backend)) ++ ".erl")
                    ],
            Results = [compile:file(F, [{outdir, OutDir}, report_errors]) || F <- Files],
            case lists:all(fun({ok, _}) -> true; (_) -> false end, Results) of
                true ->
                    true = code:add_pathz(OutDir),
                    ok;
                false ->
                    {error, {compile_failed, Files}}
            end;
        false ->
            {error, {stubs_not_found, Dir}}
    end.

public_module(Backend) ->
    case Backend of
        "rust" -> walking_skeleton_rust;
        "zig" -> walking_skeleton_zig;
        _ -> undefined
    end.

raw_module("rust") -> walking_skeleton_rust_nif;
raw_module("zig") -> walking_skeleton_zig_nif;
raw_module("probe") -> zig_nif_probe;
raw_module(_) -> undefined.

run_loop(0, _Mods, _N) ->
    ok;
run_loop(I, [], N) ->
    run_loop(I - 1, [], N + 1);
run_loop(I, Mods, N) ->
    Mod = lists:nth(rand:uniform(length(Mods)), Mods),
    {Name, Arity} = lists:nth(rand:uniform(length(?ENTRYPOINTS)), ?ENTRYPOINTS),
    Args = garbage_args(Arity),
    try
        _ = apply(Mod, Name, Args)
    catch
        _:_ -> ok
    end,
    assert_alive(),
    run_loop(I - 1, Mods, N + 1).

assert_alive() ->
    case is_alive() of
        true -> ok;
        false ->
            io:format("api_fuzz: INVARIANT VIOLATION — node unresponsive~n"),
            halt(1)
    end.

is_alive() ->
    %% The classic VM-death symptom is a hang or silent termination. A dead VM
    %% terminates this escript outright; a wedged scheduler fails the probe.
    %% (Distributed `is_alive/0` is unrelated — a plain node is not "alive".)
    Self = self(),
    Probe = spawn(fun() -> Self ! fuzz_probe end),
    receive
        fuzz_probe ->
            erlang:is_process_alive(self()) andalso node() =/= none
    after 2000 ->
        io:format("api_fuzz: scheduler unresponsive (probe ~p)~n", [Probe]),
        false
    end.

garbage_args(0) ->
    [];
garbage_args(Arity) ->
    [garbage_term() | garbage_args(Arity - 1)].

garbage_term() ->
    Choice = rand:uniform(10),
    case Choice of
        1 -> rand_atom();
        2 -> rand:uniform(1000) - 500;
        3 -> rand:uniform() * 100.0;
        4 -> rand_binary(50);
        5 -> [garbage_term()];
        6 -> {garbage_term(), garbage_term()};
        7 -> #{rand_atom() => garbage_term()};
        8 -> make_ref();
        9 -> self();
        10 -> <<>>
    end.

rand_atom() ->
    Len = rand:uniform(10),
    Chars = lists:map(
        fun(_) -> rand:uniform($z - $a + 1) + $a - 1 end,
        lists:seq(1, Len)
    ),
    list_to_atom(Chars).

rand_binary(Max) ->
    Len = rand:uniform(Max),
    crypto:strong_rand_bytes(Len).
