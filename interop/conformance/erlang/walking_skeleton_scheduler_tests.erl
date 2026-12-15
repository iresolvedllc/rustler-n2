-module(walking_skeleton_scheduler_tests).
-include_lib("eunit/include/eunit.hrl").

backends() ->
    [walking_skeleton_rust, walking_skeleton_zig].

dirty_io_work_does_not_block_the_only_normal_scheduler_test() ->
    %% The runner starts the VM with +S 1:1 +SDio 1. With a single normal
    %% scheduler, a NIF that sleeps on that scheduler prevents timer and
    %% process messages from being handled until it returns.
    ?assertEqual(1, erlang:system_info(schedulers_online)),
    ?assert(erlang:system_info(dirty_io_schedulers) >= 1),

    lists:foreach(
        fun(Mod) ->
            Parent = self(),
            Start = erlang:monotonic_time(millisecond),
            _ = erlang:send_after(30, Parent, scheduler_tick),
            _ = spawn_link(fun() ->
                Result = Mod:sleep_ms(300),
                Parent ! {slept, Result, erlang:monotonic_time(millisecond)}
            end),
            receive
                scheduler_tick ->
                    TickAt = erlang:monotonic_time(millisecond),
                    receive
                        {slept, Result, SleptAt} ->
                            ?assertEqual({ok, 300}, Result),
                            ?assert(SleptAt - Start >= 280),
                            ?assert(SleptAt - TickAt >= 100)
                    after 5000 ->
                        erlang:error(sleeper_did_not_finish)
                    end;
                {slept, Result, SleptAt} ->
                    erlang:error({
                        normal_scheduler_blocked,
                        Mod,
                        Result,
                        SleptAt - Start
                    })
            after 5000 ->
                erlang:error(scheduler_tick_never_arrived)
            end
        end,
        backends()
    ).
