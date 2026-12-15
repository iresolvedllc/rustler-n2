%% Runtime support for generated Gleam wrappers.
%%
%% Native results are inspected here and translated into scalar Gleam values.
%% Generated code never relies on the Erlang representation of a custom Gleam type.
-module(nif_interop_gleam_ffi).

-export([
    is_ok/1,
    ok_int/1,
    ok_binary/1,
    ok_resource/1,
    error_name/1,
    expect_ok_unit/1,
    ensure_nif_loaded/2,
    b64/1,
    sub_binary/3,
    repeat_binary/2,
    garbage_collect/0,
    int_/1,
    float_/1,
    atom_/1,
    list_/1,
    assert_badarg/1,
    run_concurrently/2
]).

is_ok({ok, _}) -> true;
is_ok(_) -> false.

ok_int({ok, Value}) when is_integer(Value) -> Value;
ok_int(Other) -> protocol_error({expected_ok_integer, Other}).

ok_binary({ok, Value}) when is_binary(Value) -> Value;
ok_binary(Other) -> protocol_error({expected_ok_binary, Other}).

ok_resource({ok, Value}) -> Value;
ok_resource(Other) -> protocol_error({expected_ok_resource, Other}).

error_name({error, Reason}) when is_atom(Reason) -> atom_to_binary(Reason, utf8);
error_name(Other) -> protocol_error({expected_error_atom, Other}).

expect_ok_unit(ok) -> nil;
expect_ok_unit(Other) -> protocol_error({expected_ok, Other}).

%% Idempotent loader used by generated wrappers. Paths do not include the
%% platform's shared-library suffix, matching erlang:load_nif/2.
ensure_nif_loaded(ModuleName, EnvVar) when is_binary(ModuleName), is_binary(EnvVar) ->
    Lock = {{?MODULE, ModuleName}, self()},
    case global:trans(Lock, fun() -> do_ensure_nif_loaded(ModuleName, EnvVar) end) of
        aborted -> erlang:error({nif_load_lock_aborted, ModuleName});
        Result -> Result
    end.

do_ensure_nif_loaded(ModuleName, EnvVar) ->
    case persistent_term:get({?MODULE, ModuleName}, false) of
        true ->
            nil;
        false ->
            Module = binary_to_existing_atom(ModuleName, utf8),
            Var = binary_to_list(EnvVar),
            case os:getenv(Var) of
                false ->
                    erlang:error({missing_nif_path_env, Var});
                Path ->
                    case Module:load(Path) of
                        ok ->
                            persistent_term:put({?MODULE, ModuleName}, true),
                            nil;
                        {error, {already_loaded, Module}} ->
                            persistent_term:put({?MODULE, ModuleName}, true),
                            nil;
                        Error ->
                            erlang:error({nif_load_failed, Module, Error})
                    end
            end
    end.

b64(Encoded) when is_binary(Encoded) -> base64:decode(Encoded).

sub_binary(Binary, Position, Length) when is_binary(Binary) ->
    binary:part(Binary, Position, Length).

repeat_binary(Binary, Count) when is_binary(Binary), is_integer(Count), Count >= 0 ->
    binary:copy(Binary, Count).

garbage_collect() ->
    erlang:garbage_collect(),
    nil.

int_(Value) when is_integer(Value) -> Value.
float_(Value) when is_float(Value) -> Value.
atom_(Name) when is_binary(Name) -> binary_to_atom(Name, utf8).
list_(Values) when is_list(Values) -> Values.

assert_badarg(Fun) when is_function(Fun, 0) ->
    try Fun() of
        Value -> erlang:error({expected_badarg, Value})
    catch
        error:badarg -> nil;
        Class:Reason:Stack ->
            erlang:error({expected_badarg, {Class, Reason, Stack}})
    end.

run_concurrently(Fun, Workers) when is_function(Fun, 0), is_integer(Workers), Workers > 0 ->
    Parent = self(),
    Pids = [
        spawn(fun() ->
            Result = try Fun() of
                Value -> {ok, Value}
            catch
                Class:Reason -> {error, {Class, Reason}}
            end,
            Parent ! {self(), Result}
        end)
        || _ <- lists:seq(1, Workers)
    ],
    lists:foreach(
        fun(Pid) ->
            receive
                {Pid, {ok, _}} -> ok;
                {Pid, {error, Error}} -> erlang:error({concurrent_failure, Error})
            after 30000 ->
                erlang:error({concurrent_timeout, Pid})
            end
        end,
        Pids
    ),
    nil.

protocol_error(Detail) ->
    erlang:error({native_protocol_violation, Detail}).
