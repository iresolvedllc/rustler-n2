-module(walking_skeleton_runtime_tests).
-include_lib("eunit/include/eunit.hrl").

backends() ->
    [
        {walking_skeleton_rust, walking_skeleton_rust_nif},
        {walking_skeleton_zig, walking_skeleton_zig_nif}
    ].

concurrent_increments_are_atomic_test() ->
    lists:foreach(
        fun({Mod, _Raw}) ->
            Counter = Mod:counter_new(0),
            Parent = self(),
            Workers = 24,
            PerWorker = 200,
            Pids = [
                spawn_link(fun() ->
                    ok = increment_many(Mod, Counter, PerWorker),
                    Parent ! {self(), done}
                end)
                || _ <- lists:seq(1, Workers)
            ],
            lists:foreach(
                fun(Pid) ->
                    receive
                        {Pid, done} -> ok
                    after 30000 ->
                        ?assert(false)
                    end
                end,
                Pids
            ),
            ?assertEqual({ok, Workers * PerWorker}, Mod:counter_add(Counter, 0))
        end,
        backends()
    ).

increment_many(_Mod, _Counter, 0) ->
    ok;
increment_many(Mod, Counter, N) ->
    {ok, _} = Mod:counter_add(Counter, 1),
    increment_many(Mod, Counter, N - 1).

close_racing_with_increments_has_defined_outcomes_test() ->
    lists:foreach(
        fun({Mod, _Raw}) ->
            Counter = Mod:counter_new(0),
            Parent = self(),
            Workers = 16,
            Pids = [
                spawn_link(fun() ->
                    Results = [Mod:counter_add(Counter, 1) || _ <- lists:seq(1, 100)],
                    Parent ! {self(), Results}
                end)
                || _ <- lists:seq(1, Workers)
            ],
            ClosePid = spawn_link(fun() ->
                Parent ! {self(), Mod:counter_close(Counter)}
            end),
            Results = lists:append([
                receive
                    {Pid, WorkerResults} -> WorkerResults
                after 30000 ->
                    ?assert(false)
                end
                || Pid <- Pids
            ]),
            receive
                {ClosePid, CloseResult} -> ?assertEqual(ok, CloseResult)
            after 30000 ->
                ?assert(false)
            end,
            lists:foreach(
                fun(Result) ->
                    case Result of
                        {ok, Value} when is_integer(Value) -> ok;
                        {error, closed} -> ok;
                        Other -> ?assertEqual({valid_outcome, Result}, Other)
                    end
                end,
                Results
            ),
            ?assertEqual({error, closed}, Mod:counter_add(Counter, 1))
        end,
        backends()
    ).

resource_remains_valid_across_processes_test() ->
    lists:foreach(
        fun({Mod, _Raw}) ->
            Counter = Mod:counter_new(1),
            Parent = self(),
            spawn_link(fun() -> Parent ! {self(), Mod:counter_add(Counter, 4)} end),
            receive
                {_Pid, Result} -> ?assertEqual({ok, 5}, Result)
            after 30000 ->
                ?assert(false)
            end,
            ?assertEqual({ok, 6}, Mod:counter_add(Counter, 1))
        end,
        backends()
    ).

binaries_survive_subbinary_slicing_and_gc_test() ->
    lists:foreach(
        fun({Mod, _Raw}) ->
            Large = binary:copy(<<0, 1, 2, 3, 255, 128, 64, 32>>, 131072),
            Slice = binary:part(Large, 123, 8193),
            ?assertEqual(Slice, Mod:echo_binary(Slice)),
            erlang:garbage_collect(),
            ?assertEqual(Large, Mod:echo_binary(Large)),
            ?assertEqual(Slice, Mod:echo_binary(Slice))
        end,
        backends()
    ).

abandoned_and_closed_resources_survive_gc_test() ->
    lists:foreach(
        fun({Mod, _Raw}) ->
            lists:foreach(
                fun(Index) ->
                    Counter = Mod:counter_new(Index),
                    case Index rem 2 of
                        0 -> ?assertEqual(ok, Mod:counter_close(Counter));
                        1 -> ?assertEqual({ok, Index + 1}, Mod:counter_add(Counter, 1))
                    end
                end,
                lists:seq(1, 2000)
            ),
            erlang:garbage_collect(),
            Counter = Mod:counter_new(7),
            ?assertEqual({ok, 8}, Mod:counter_add(Counter, 1))
        end,
        backends()
    ).

wrong_raw_arity_is_rejected_test() ->
    lists:foreach(
        fun({_Mod, Raw}) ->
            ?assertError(undef, erlang:apply(Raw, add, [1]))
        end,
        backends()
    ).

resource_types_are_isolated_between_native_modules_test() ->
    RustCounter = walking_skeleton_rust:counter_new(1),
    ZigCounter = walking_skeleton_zig:counter_new(1),
    ?assertError(badarg, walking_skeleton_zig:counter_add(RustCounter, 1)),
    ?assertError(badarg, walking_skeleton_rust:counter_add(ZigCounter, 1)),
    ?assertEqual({ok, 2}, walking_skeleton_rust:counter_add(RustCounter, 1)),
    ?assertEqual({ok, 2}, walking_skeleton_zig:counter_add(ZigCounter, 1)).
