#!/usr/bin/env escript
%%! -noshell
-mode(compile).

%% corpusgen: deterministic seeded case-corpus generator for nifgen contracts.
%%
%% Usage:
%%   corpusgen CONTRACT --seed SEED --out FILE
%%
%% Emits a schema-1 case corpus of type-correct VALID cases, suitable as an
%% extra --cases input to nifgen. The output is byte-identical for the same
%% contract bytes and seed: the RNG is seeded from the seed alone (exsss) and
%% the JSON encoder is fixed.
%%
%% The generated corpus is a cross-language differential corpus: every case is
%% valid per the contract, so all three frontends run identical seeded-random
%% inputs through their wrappers. Expected results are computed here in plain
%% Erlang arithmetic, mirroring the contract's checked-arithmetic semantics
%% (add and counter_add overflow to {error, overflow} and retain the previous
%% value; sleep_ms rejects negative durations).
%%
%% corpusgen understands the walking-skeleton contract subset: i64 and binary
%% scalars, the counter resource lifecycle, and result returns with the
%% overflow, closed, and invalid_duration errors. Any other contract shape
%% fails loudly instead of emitting silently wrong cases.

main(Args) ->
    try
        ok = run(Args)
    catch
        Class:Reason:Stack ->
            io:format(standard_error, "corpusgen: ~p:~p~n~p~n", [Class, Reason, Stack]),
            halt(1)
    end.

run(["--help"]) ->
    io:format("usage: corpusgen CONTRACT --seed SEED --out FILE~n"),
    halt(0);
run([ContractPath | Rest]) ->
    Opts = parse_opts(Rest, #{}),
    Seed = required(seed, Opts),
    Out = required(out, Opts),
    {ok, ContractBin} = file:read_file(ContractPath),
    Contract = decode_json(ContractBin),
    Model = read_model(Contract),
    assert_shapes(Model),
    _ = rand:seed(exsss, seed_triple(Seed)),
    Cases = generate_cases(Seed),
    Json = encode_json(#{
        <<"schema">> => 1,
        <<"contract">> => list_to_binary(maps:get(name, Model)),
        <<"cases">> => Cases}),
    ok = file:write_file(Out, [Json, $\n]),
    io:format("corpusgen: wrote ~p cases to ~s~n", [length(Cases), Out]);
run(_) ->
    io:format(standard_error, "usage: corpusgen CONTRACT --seed SEED --out FILE~n", []),
    halt(2).

parse_opts([], Acc) -> Acc;
parse_opts(["--seed", Value | Rest], Acc) ->
    try list_to_integer(Value) of
        N when is_integer(N) -> parse_opts(Rest, Acc#{seed => N})
    catch
        _:_ -> fail({invalid_seed, Value})
    end;
parse_opts(["--out", Value | Rest], Acc) -> parse_opts(Rest, Acc#{out => Value});
parse_opts([Other | _], _Acc) -> fail({unknown_option, Other}).

required(Key, Opts) ->
    case maps:find(Key, Opts) of
        {ok, Value} -> Value;
        error -> fail({missing_option, Key})
    end.

decode_json(Bin) ->
    try json:decode(Bin) of
        Doc -> Doc
    catch
        Class:Reason -> fail({invalid_json, Class, Reason})
    end.

fail(Reason) -> erlang:error({corpusgen, Reason}).

%% ------------------------------------------------------------------
%% Contract model
%% ------------------------------------------------------------------

read_model(Contract) when is_map(Contract) ->
    case maps:get(<<"schema">>, Contract, undefined) of
        1 -> ok;
        _ -> fail(bad_contract_schema)
    end,
    Name = maps:get(<<"name">>, Contract, undefined),
    is_binary(Name) orelse fail(bad_contract_name),
    Fns = maps:get(<<"functions">>, Contract, undefined),
    is_list(Fns) orelse fail(bad_contract_functions),
    ByName = maps:from_list(
        [begin
             FnName = maps:get(<<"name">>, F, undefined),
             is_binary(FnName) orelse fail({bad_function, F}),
             {binary_to_list(FnName), read_fn(F)}
         end || F <- Fns, is_map(F)]),
    #{name => binary_to_list(Name), functions => ByName};
read_model(_) -> fail(bad_contract).

read_fn(F) ->
    ArgsRaw = maps:get(<<"args">>, F, []),
    is_list(ArgsRaw) orelse fail({bad_function, F}),
    #{args => [read_type(maps:get(<<"type">>, A, undefined)) || A <- ArgsRaw],
      returns => read_type(maps:get(<<"returns">>, F, undefined))}.

read_type(<<"i64">>) -> i64;
read_type(<<"binary">>) -> binary;
read_type(<<"unit">>) -> unit;
read_type(#{<<"resource">> := R}) when is_binary(R) -> {resource, binary_to_list(R)};
read_type(#{<<"result">> := #{<<"ok">> := Ok, <<"error">> := Errs}}) when is_list(Errs) ->
    {result, read_type(Ok), Errs};
read_type(Other) -> fail({unsupported_type, Other}).

%% corpusgen only emits cases it can compute correct expectations for, so the
%% contract must have exactly the signatures below.
assert_shapes(#{functions := Fns}) ->
    Add = fn(Fns, "add"),
    expect(maps:get(args, Add), [i64, i64], add_args),
    {result, i64, AddErrs} = maps:get(returns, Add),
    lists:member(<<"overflow">>, AddErrs) orelse fail({missing_error, add, overflow}),

    Echo = fn(Fns, "echo_binary"),
    expect(maps:get(args, Echo), [binary], echo_binary_args),
    expect(maps:get(returns, Echo), binary, echo_binary_returns),

    New = fn(Fns, "counter_new"),
    expect(maps:get(args, New), [i64], counter_new_args),
    case maps:get(returns, New) of
        {resource, _} -> ok;
        OtherNewReturns -> fail({shape_mismatch, counter_new_returns, {resource, any}, OtherNewReturns})
    end,

    CounterAdd = fn(Fns, "counter_add"),
    case maps:get(args, CounterAdd) of
        [{resource, _}, i64] -> ok;
        OtherCounterAddArgs -> fail({shape_mismatch, counter_add_args, [resource, i64], OtherCounterAddArgs})
    end,
    {result, i64, CounterAddErrs} = maps:get(returns, CounterAdd),
    lists:member(<<"overflow">>, CounterAddErrs)
        orelse fail({missing_error, counter_add, overflow}),
    lists:member(<<"closed">>, CounterAddErrs)
        orelse fail({missing_error, counter_add, closed}),

    Close = fn(Fns, "counter_close"),
    case maps:get(args, Close) of
        [{resource, _}] -> ok;
        OtherCloseArgs -> fail({shape_mismatch, counter_close_args, [resource], OtherCloseArgs})
    end,
    expect(maps:get(returns, Close), unit, counter_close_returns),

    Sleep = fn(Fns, "sleep_ms"),
    expect(maps:get(args, Sleep), [i64], sleep_ms_args),
    {result, i64, SleepErrs} = maps:get(returns, Sleep),
    lists:member(<<"invalid_duration">>, SleepErrs)
        orelse fail({missing_error, sleep_ms, invalid_duration}),
    ok.

fn(Fns, Name) ->
    case maps:find(Name, Fns) of
        {ok, Fn} -> Fn;
        error -> fail({missing_function, Name})
    end.

expect(Actual, Expected, What) ->
    case Actual of
        Expected -> ok;
        _ -> fail({shape_mismatch, What, Expected, Actual})
    end.

%% ------------------------------------------------------------------
%% Seeded RNG
%% ------------------------------------------------------------------

seed_triple(Seed) when is_integer(Seed) ->
    <<A:32, B:32, C:32, _/binary>> =
        crypto:hash(sha256, ["corpusgen/", integer_to_binary(Seed)]),
    {A, B, C}.

rand_i64() ->
    <<V:64/signed-integer>> = rand:bytes(8),
    V.

rand_int(N) -> rand:uniform(N).

%% ------------------------------------------------------------------
%% Case generation
%% ------------------------------------------------------------------

%% 28 cases per seed: 11 add calls (boundary and random), 8 echo_binary calls
%% (empty, NUL bytes, invalid UTF-8, random sizes 0..2000), 4 sleep_ms calls
%% (0, two small, one invalid_duration), 2 counter scripts ending closed, and
%% 3 raw valid-payload calls. Ids are "rand_<seed>_<n>" with a global counter.

generate_cases(Seed) ->
    Prefix = ["rand_", integer_to_binary(Seed), "_"],
    {AddCases, N1} = add_cases(Prefix, 0),
    {EchoCases, N2} = echo_cases(Prefix, N1),
    {SleepCases, N3} = sleep_cases(Prefix, N2),
    {ScriptCases, N4} = script_cases(Prefix, N3),
    {RawCases, N5} = raw_cases(Prefix, N4),
    _ = N5,
    lists:append([AddCases, EchoCases, SleepCases, ScriptCases, RawCases]).

case_id(Prefix, N) ->
    iolist_to_binary([Prefix, integer_to_binary(N)]).

add_cases(Prefix, N0) ->
    Max = 9223372036854775807,
    Min = -9223372036854775808,
    FixedPairs = [
        {Min, 0},    %% ok: i64 min unchanged
        {Max, 0},    %% ok: i64 max unchanged
        {Max, 1},    %% error: overflow above
        {Min, -1},   %% error: overflow below
        {Max, -1},   %% ok: max - 1
        {Min, 1}     %% ok: min + 1
    ],
    RandomPairs = [{rand_i64(), rand_i64()} || _ <- lists:seq(1, 5)],
    emit_calls(<<"add">>, FixedPairs ++ RandomPairs, Prefix, N0,
               fun({_A, _B} = Pair) -> add_case_fields(Pair) end).

add_case_fields({A, B}) ->
    Sum = A + B,
    Expect = case Sum >= -9223372036854775808 andalso Sum =< 9223372036854775807 of
        true -> #{<<"ok">> => int_value(Sum)};
        false -> #{<<"error">> => <<"overflow">>}
    end,
    #{args => [int_arg(A), int_arg(B)], expect => Expect}.

echo_cases(Prefix, N0) ->
    NulSize = 1 + rand_int(64),
    InvalidSize = 3 + rand_int(64),
    RandomSizes = [rand_int(2001) - 1, 64 + rand_int(128), rand_int(2001) - 1, 1024, 2000],
    Bins = [<<>>]
        ++ [binary:copy(<<0>>, NulSize)]
        ++ [invalid_utf8(InvalidSize)]
        ++ [rand_bytes(Size) || Size <- RandomSizes],
    emit_calls(<<"echo_binary">>, Bins, Prefix, N0,
               fun(Bin) -> #{args => [bin_arg(Bin)],
                             expect => #{<<"value">> => bin_value(Bin)}} end).

rand_bytes(0) -> <<>>;
rand_bytes(N) -> rand:bytes(N).

%% A repeating pattern of 0xFF, 0x80, and 0xFE bytes: every repetition starts
%% with an invalid UTF-8 leading byte, so the binary is never valid text.
invalid_utf8(N) ->
    Pattern = <<16#FF, 16#80, 16#FE>>,
    Full = binary:copy(Pattern, (N div 3) + 1),
    binary:part(Full, 0, N).

sleep_cases(Prefix, N0) ->
    Ms1 = 1 + rand_int(50),
    Ms2 = 1 + rand_int(50),
    Inputs = [0, Ms1, Ms2, -1],
    emit_calls(<<"sleep_ms">>, Inputs, Prefix, N0,
               fun(Ms) when Ms >= 0 -> #{args => [int_arg(Ms)],
                                         expect => #{<<"ok">> => int_value(Ms)}};
                  (Ms) -> #{args => [int_arg(Ms)],
                            expect => #{<<"error">> => <<"invalid_duration">>}}
               end).

script_cases(Prefix, N0) ->
    {ScriptA, N1} = counter_walk_script(Prefix, N0),
    {ScriptB, N2} = counter_boundary_script(Prefix, N1),
    {[ScriptA, ScriptB], N2}.

%% Random walk: 2..4 counter_add steps with small deltas, then close, then a
%% final step proving the resource answers {error, closed}.
counter_walk_script(Prefix, N) ->
    Initial = -1000 + rand_int(2001),
    AddSteps = 2 + rand_int(3),
    Deltas = [rand_int(1001) - 500 || _ <- lists:seq(1, AddSteps)],
    AddStepsJson = walk_steps(Deltas, Initial),
    Steps = [
        #{<<"capture">> => <<"c">>,
          <<"function">> => <<"counter_new">>,
          <<"args">> => [int_arg(Initial)]}
    ] ++ AddStepsJson ++ [
        #{<<"function">> => <<"counter_close">>,
          <<"args">> => [var_arg(<<"c">>)],
          <<"expect">> => #{<<"value">> => #{<<"atom">> => <<"ok">>}}},
        #{<<"function">> => <<"counter_add">>,
          <<"args">> => [var_arg(<<"c">>), int_arg(1)],
          <<"expect">> => #{<<"error">> => <<"closed">>}}
    ],
    {#{<<"id">> => case_id(Prefix, N), <<"kind">> => <<"script">>, <<"steps">> => Steps},
     N + 1}.

walk_steps([], _Value) -> [];
walk_steps([Delta | Rest], Value) ->
    NewValue = Value + Delta,
    [#{<<"function">> => <<"counter_add">>,
       <<"args">> => [var_arg(<<"c">>), int_arg(Delta)],
       <<"expect">> => #{<<"ok">> => int_value(NewValue)}}
    | walk_steps(Rest, NewValue)].

%% Near-maximum counter: one random addition that may overflow (the previous
%% value is retained), a recovery subtraction that always succeeds, then close
%% and the closed check.
counter_boundary_script(Prefix, N) ->
    Max = 9223372036854775807,
    Initial = Max - rand_int(1000),
    Delta = rand_int(2000),
    Sum = Initial + Delta,
    {OverflowStep, ValueAfter} = case Sum > Max of
        true ->
            {#{<<"function">> => <<"counter_add">>,
               <<"args">> => [var_arg(<<"c">>), int_arg(Delta)],
               <<"expect">> => #{<<"error">> => <<"overflow">>}},
             Initial};
        false ->
            {#{<<"function">> => <<"counter_add">>,
               <<"args">> => [var_arg(<<"c">>), int_arg(Delta)],
               <<"expect">> => #{<<"ok">> => int_value(Sum)}},
             Sum}
    end,
    Steps = [
        #{<<"capture">> => <<"c">>,
          <<"function">> => <<"counter_new">>,
          <<"args">> => [int_arg(Initial)]},
        OverflowStep,
        #{<<"function">> => <<"counter_add">>,
          <<"args">> => [var_arg(<<"c">>), int_arg(-1)],
          <<"expect">> => #{<<"ok">> => int_value(ValueAfter - 1)}},
        #{<<"function">> => <<"counter_close">>,
          <<"args">> => [var_arg(<<"c">>)],
          <<"expect">> => #{<<"value">> => #{<<"atom">> => <<"ok">>}}},
        #{<<"function">> => <<"counter_add">>,
          <<"args">> => [var_arg(<<"c">>), int_arg(1)],
          <<"expect">> => #{<<"error">> => <<"closed">>}}
    ],
    {#{<<"id">> => case_id(Prefix, N), <<"kind">> => <<"script">>, <<"steps">> => Steps},
     N + 1}.

%% Valid payloads through the raw entry points. The existing checked-in corpus
%% only contains malformed raw cases; these three prove the raw NIF surface
%% also answers correct input with the documented result.
raw_cases(Prefix, N0) ->
    A = rand_int(2001) - 1000,
    B = rand_int(2001) - 1000,
    Bin = rand_bytes(1 + rand_int(64)),
    Cases = [
        #{<<"id">> => case_id(Prefix, N0),
          <<"via">> => <<"raw">>,
          <<"function">> => <<"add">>,
          <<"args">> => [int_arg(A), int_arg(B)],
          <<"expect">> => #{<<"ok">> => int_value(A + B)}},
        #{<<"id">> => case_id(Prefix, N0 + 1),
          <<"via">> => <<"raw">>,
          <<"function">> => <<"echo_binary">>,
          <<"args">> => [bin_arg(Bin)],
          <<"expect">> => #{<<"value">> => bin_value(Bin)}},
        #{<<"id">> => case_id(Prefix, N0 + 2),
          <<"via">> => <<"raw">>,
          <<"function">> => <<"sleep_ms">>,
          <<"args">> => [int_arg(0)],
          <<"expect">> => #{<<"ok">> => int_value(0)}}
    ],
    {Cases, N0 + 3}.

emit_calls(Function, Inputs, Prefix, N0, FieldsOf) ->
    {Cases, N1} = lists:mapfoldl(
        fun(Input, N) ->
            Fields = FieldsOf(Input),
            {#{<<"id">> => case_id(Prefix, N),
               <<"function">> => Function,
               <<"args">> => maps:get(args, Fields),
               <<"expect">> => maps:get(expect, Fields)},
             N + 1}
        end, N0, Inputs),
    {Cases, N1}.

int_arg(N) -> #{<<"i64">> => N}.
int_value(N) -> #{<<"i64">> => N}.
bin_arg(Bin) -> #{<<"binary_b64">> => base64:encode(Bin)}.
bin_value(Bin) -> #{<<"binary_b64">> => base64:encode(Bin)}.
var_arg(Name) -> #{<<"var">> => Name}.

%% ------------------------------------------------------------------
%% JSON encoding (pretty, sorted keys, deterministic)
%% ------------------------------------------------------------------

encode_json(Term) ->
    iolist_to_binary(encode(Term, 0)).

encode(Map, Indent) when is_map(Map) ->
    Keys = lists:sort(maps:keys(Map)),
    case Keys of
        [] -> <<"{}">>;
        _ ->
            Body = lists:join(<<",\n">>,
                              [[indent(Indent + 1), json_string(Key), <<": ">>,
                                encode(maps:get(Key, Map), Indent + 1)]
                               || Key <- Keys]),
            [<<"{\n">>, Body, <<"\n">>, indent(Indent), <<"}">>]
    end;
encode(List, Indent) when is_list(List) ->
    case List of
        [] -> <<"[]">>;
        _ ->
            Body = lists:join(<<",\n">>,
                              [[indent(Indent + 1), encode(Item, Indent + 1)]
                               || Item <- List]),
            [<<"[\n">>, Body, <<"\n">>, indent(Indent), <<"]">>]
    end;
encode(Bin, _Indent) when is_binary(Bin) -> json_string(Bin);
encode(Int, _Indent) when is_integer(Int) -> integer_to_binary(Int);
encode(true, _Indent) -> <<"true">>;
encode(false, _Indent) -> <<"false">>;
encode(null, _Indent) -> <<"null">>;
encode(Other, _Indent) -> fail({unsupported_json_term, Other}).

json_string(Bin) when is_binary(Bin) ->
    [$", escape_bin(Bin), $"].

escape_bin(Bin) ->
    << <<(escape_char(Char))/binary>> || <<Char/utf8>> <= Bin >>.

escape_char($") -> <<"\\\"">>;
escape_char($\\) -> <<"\\\\">>;
escape_char(Char) when Char >= 0, Char < 16#20 ->
    unicode:characters_to_binary(io_lib:format("\\u~4.16.0b", [Char]));
escape_char(Char) -> <<Char/utf8>>.

indent(N) when N > 0 -> binary:copy(<<"  ">>, N);
indent(0) -> <<>>.
