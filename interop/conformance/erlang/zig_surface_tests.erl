%% Surface conformance tests for the zig_nif runtime, driven through the real
%% BEAM via the test-only `zig_nif_probe` NIF library (see
%% interop/native/zig_nif_probe). Run with interop/conformance/run-zig-surface.sh,
%% which compiles this module, loads the probe NIF, and starts the VM.
%%
%% The suite is run twice by the runner: once with +S 1:1 +SDio 1 (making the
%% dirty-IO non-blocking check meaningful) and once with the default scheduler
%% count (giving the mutex stress test real parallelism).
-module(zig_surface_tests).
-include_lib("eunit/include/eunit.hrl").

%% --- integer decoding -------------------------------------------------------

integer_value_roundtrips_test() ->
    ?assertEqual({ok, 42}, zig_nif_probe:probe_integer_value(42)),
    ?assertEqual({ok, 0}, zig_nif_probe:probe_integer_value(0)),
    ?assertEqual({ok, -42}, zig_nif_probe:probe_integer_value(-42)),
    MinInt = -9223372036854775808,
    MaxInt = 9223372036854775807,
    ?assertEqual({ok, MinInt}, zig_nif_probe:probe_integer_value(MinInt)),
    ?assertEqual({ok, MaxInt}, zig_nif_probe:probe_integer_value(MaxInt)).

integer_value_rejects_non_integers_test() ->
    ?assertError(badarg, zig_nif_probe:probe_integer_value(not_an_integer)),
    ?assertError(badarg, zig_nif_probe:probe_integer_value(<<"42">>)),
    ?assertError(badarg, zig_nif_probe:probe_integer_value(3.14)),
    ?assertError(badarg, zig_nif_probe:probe_integer_value({42})),
    %% Bignums outside the i64 range are rejected as well.
    ?assertError(badarg, zig_nif_probe:probe_integer_value(9223372036854775808)),
    ?assertError(badarg, zig_nif_probe:probe_integer_value(-9223372036854775809)).

%% --- binaries ---------------------------------------------------------------

binary_slice_roundtrips_bytes_test() ->
    ?assertEqual(<<"hello">>, zig_nif_probe:probe_binary_slice(<<"hello">>)),
    ?assertEqual(<<>>, zig_nif_probe:probe_binary_slice(<<>>)),
    %% NUL bytes and invalid UTF-8 survive verbatim.
    Raw = <<0, 1, 255, 254, 128, 0, "not utf8: ", 255, 128>>,
    ?assertEqual(Raw, zig_nif_probe:probe_binary_slice(Raw)),
    Large = binary:copy(<<0, 1, 2, 3, 255, 128, 64, 32>>, 8192),
    ?assertEqual(Large, zig_nif_probe:probe_binary_slice(Large)).

binary_slice_rejects_non_binaries_test() ->
    ?assertError(badarg, zig_nif_probe:probe_binary_slice([1, 2, 3])),
    ?assertError(badarg, zig_nif_probe:probe_binary_slice([<<"a">>, <<"b">>])),
    ?assertError(badarg, zig_nif_probe:probe_binary_slice(not_a_binary)),
    ?assertError(badarg, zig_nif_probe:probe_binary_slice(3.14)),
    ?assertError(badarg, zig_nif_probe:probe_binary_slice({})).

copy_binary_preserves_bytes_test() ->
    ?assertEqual(<<"hello">>, zig_nif_probe:probe_copy_binary(<<"hello">>)),
    ?assertEqual(<<>>, zig_nif_probe:probe_copy_binary(<<>>)),
    Raw = <<0, 1, 255, 254, 128, 0, "not utf8: ", 255, 128>>,
    ?assertEqual(Raw, zig_nif_probe:probe_copy_binary(Raw)),
    %% Exactly fills the stack-scratch copy path (64 KiB) and one byte over
    %% exercises its fallback to the borrowed path.
    ScratchSized = binary:copy(<<9, 0, 255, 1>>, 16384),
    ?assertEqual(ScratchSized, zig_nif_probe:probe_copy_binary(ScratchSized)),
    OverScratch = <<ScratchSized/binary, 7>>,
    ?assertEqual(OverScratch, zig_nif_probe:probe_copy_binary(OverScratch)),
    ?assertError(badarg, zig_nif_probe:probe_copy_binary(not_a_binary)).

%% --- resources --------------------------------------------------------------

resource_lifecycle_test() ->
    Resource = zig_nif_probe:probe_resource_new(10),
    ?assertEqual({ok, 10}, zig_nif_probe:probe_resource_get(Resource)),
    ?assertEqual({ok, 15}, zig_nif_probe:probe_resource_add(Resource, 5)),
    ?assertEqual({ok, 15}, zig_nif_probe:probe_resource_get(Resource)),
    ?assertEqual({ok, 15}, zig_nif_probe:probe_resource_close(Resource)),
    ?assertEqual({error, closed}, zig_nif_probe:probe_resource_add(Resource, 1)),
    ?assertEqual(ok, zig_nif_probe:probe_resource_close(Resource)),
    ?assertError(badarg, zig_nif_probe:probe_resource_new(not_an_integer)).

resource_rejects_non_resource_terms_test() ->
    ?assertError(badarg, zig_nif_probe:probe_resource_get(7)),
    ?assertError(badarg, zig_nif_probe:probe_resource_get(not_a_resource)),
    ?assertError(badarg, zig_nif_probe:probe_resource_get(<<1, 2, 3>>)),
    ?assertError(badarg, zig_nif_probe:probe_resource_get({})),
    ?assertError(badarg, zig_nif_probe:probe_resource_add(7, 1)),
    ?assertError(badarg, zig_nif_probe:probe_resource_close(7)),
    ?assertError(badarg, zig_nif_probe:probe_resource_add(not_a_resource, not_an_integer)).

%% The walking-skeleton counter is a resource of a different native module.
%% Decided behaviour: the probe rejects foreign resource terms with badarg,
%% and the walking skeleton rejects probe resources the same way.
resource_types_are_isolated_between_native_modules_test() ->
    ProbeResource = zig_nif_probe:probe_resource_new(1),
    SkeletonCounter = walking_skeleton_zig:counter_new(1),
    ?assertError(badarg, zig_nif_probe:probe_resource_get(SkeletonCounter)),
    ?assertError(badarg, zig_nif_probe:probe_resource_add(SkeletonCounter, 1)),
    ?assertError(badarg, zig_nif_probe:probe_resource_close(SkeletonCounter)),
    ?assertError(badarg, walking_skeleton_zig:counter_add(ProbeResource, 1)),
    ?assertError(badarg, walking_skeleton_zig:counter_close(ProbeResource)),
    %% Both still work on their own terms afterwards.
    ?assertEqual({ok, 2}, walking_skeleton_zig:counter_add(SkeletonCounter, 1)),
    ?assertEqual({ok, 2}, zig_nif_probe:probe_resource_add(ProbeResource, 1)).

%% --- concurrency ------------------------------------------------------------

%% These tests spawn workers or sleep; give them room beyond eunit's default
%% 5 s per-test timeout so a loaded machine cannot spuriously cancel them.
concurrent_adds_total_exactly_under_mutex_test_() ->
    {timeout, 30, fun concurrent_adds_total_exactly_under_mutex/0}.

concurrent_adds_total_exactly_under_mutex() ->
    Resource = zig_nif_probe:probe_resource_new(0),
    Parent = self(),
    Workers = 20,
    PerWorker = 100,
    Pids = [
        spawn_link(fun() ->
            ok = add_many(Resource, PerWorker),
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
    ?assertEqual({ok, Workers * PerWorker}, zig_nif_probe:probe_resource_get(Resource)),
    ?assertEqual({ok, Workers * PerWorker + 1}, zig_nif_probe:probe_resource_add(Resource, 1)).

add_many(_Resource, 0) ->
    ok;
add_many(Resource, N) ->
    {ok, _} = zig_nif_probe:probe_resource_add(Resource, 1),
    add_many(Resource, N - 1).

%% --- map lookups ------------------------------------------------------------

map_lookups_with_runtime_keys_test() ->
    Map = #{<<"name">> => <<"zig">>, <<"count">> => 7, name => <<"atom-key">>, count => 7},
    ?assertEqual(true, zig_nif_probe:probe_map_binary_equals(Map, <<"name">>, <<"zig">>)),
    ?assertEqual(false, zig_nif_probe:probe_map_binary_equals(Map, <<"missing">>, <<"zig">>)),
    ?assertEqual(false, zig_nif_probe:probe_map_binary_equals(Map, <<"name">>, <<"other">>)),
    ?assertEqual(false, zig_nif_probe:probe_map_binary_equals(Map, <<"name">>, <<>>)),
    ?assertEqual(true, zig_nif_probe:probe_map_int_equals(Map, <<"count">>, 7)),
    ?assertEqual(false, zig_nif_probe:probe_map_int_equals(Map, <<"count">>, 8)),
    ?assertEqual(false, zig_nif_probe:probe_map_int_equals(Map, <<"missing">>, 7)),
    %% The key term is used as given: atoms look up atom keys, and there is
    %% no binary-to-atom conversion, so a binary key misses an atom-keyed map.
    ?assertEqual(true, zig_nif_probe:probe_map_int_equals(#{count => 7}, count, 7)),
    ?assertEqual(false, zig_nif_probe:probe_map_int_equals(#{count => 7}, other, 7)),
    ?assertEqual(false, zig_nif_probe:probe_map_int_equals(#{count => 7}, <<"count">>, 7)),
    %% Non-maps simply compare unequal, malformed expectations are badarg.
    ?assertEqual(false, zig_nif_probe:probe_map_binary_equals(not_a_map, <<"name">>, <<"zig">>)),
    ?assertEqual(false, zig_nif_probe:probe_map_int_equals(not_a_map, <<"count">>, 7)),
    ?assertError(badarg, zig_nif_probe:probe_map_int_equals(Map, <<"count">>, not_an_integer)),
    ?assertError(badarg, zig_nif_probe:probe_map_binary_equals(Map, <<"name">>, not_a_binary)).

%% --- term construction ------------------------------------------------------

make_terms_builds_the_expected_tuple_test() ->
    ?assertEqual({test, 42, {a, b}}, zig_nif_probe:probe_make_terms()).

%% --- resource lifetime ------------------------------------------------------

live_resource_count_returns_to_zero_after_gc_test_() ->
    {timeout, 30, fun live_resource_count_returns_to_zero_after_gc/0}.

live_resource_count_returns_to_zero_after_gc() ->
    %% The resource terms are dropped immediately inside a helper process: the
    %% list is never bound, and the process exit sweep releases every resource
    %% it referenced, so the parent only has to confirm the count. The exit
    %% reason is deliberately not inspected: any exit releases the resources.
    {Worker, WorkerMonitor} = erlang:spawn_monitor(fun() ->
        [zig_nif_probe:probe_resource_new(I) || I <- lists:seq(1, 500)],
        ok
    end),
    receive
        {'DOWN', WorkerMonitor, process, Worker, _Reason} -> ok
    after 5000 ->
        erlang:error(worker_did_not_exit)
    end,
    %% Release can straggle behind the DOWN signal under load, so poll (with
    %% garbage collection) until the count settles at zero.
    settle_live_count(500).

settle_live_count(0) ->
    erlang:error(live_count_did_not_settle_to_zero);
settle_live_count(Attempts) ->
    erlang:garbage_collect(),
    case zig_nif_probe:probe_resource_live_count() of
        0 -> ok;
        _Other ->
            timer:sleep(10),
            settle_live_count(Attempts - 1)
    end.

%% --- dirty scheduling -------------------------------------------------------

%% Strict blocking check (single normal scheduler): a dirty-IO NIF must not
%% prevent timer messages from being handled while it sleeps. The runner's
%% +S 1:1 +SDio 1 pass runs this branch; the multi-scheduler pass only gets
%% the relaxed smoke check below.
dirty_io_probe_does_not_block_the_only_normal_scheduler_test_() ->
    {timeout, 30, fun dirty_io_probe_does_not_block_the_only_normal_scheduler/0}.

dirty_io_probe_does_not_block_the_only_normal_scheduler() ->
    ?assert(erlang:system_info(dirty_io_schedulers) >= 1),
    case erlang:system_info(schedulers_online) of
        1 ->
            Parent = self(),
            Start = erlang:monotonic_time(millisecond),
            _ = erlang:send_after(30, Parent, scheduler_tick),
            _ = spawn_link(fun() ->
                Result = zig_nif_probe:probe_sleep_dirty(300),
                Parent ! {slept, Result, erlang:monotonic_time(millisecond)}
            end),
            receive
                scheduler_tick ->
                    TickAt = erlang:monotonic_time(millisecond),
                    receive
                        {slept, Result, SleptAt} ->
                            ?assertEqual(ok, Result),
                            ?assert(SleptAt - Start >= 280),
                            ?assert(SleptAt - TickAt >= 100)
                    after 5000 ->
                        erlang:error(sleeper_did_not_finish)
                    end;
                {slept, Result, _SleptAt} ->
                    erlang:error({normal_scheduler_blocked, Result})
            after 5000 ->
                erlang:error(scheduler_tick_never_arrived)
            end;
        _ManySchedulers ->
            Start = erlang:monotonic_time(millisecond),
            ?assertEqual(ok, zig_nif_probe:probe_sleep_dirty(50)),
            ?assert(erlang:monotonic_time(millisecond) - Start >= 40)
    end.
