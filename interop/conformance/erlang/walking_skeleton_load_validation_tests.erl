-module(walking_skeleton_load_validation_tests).
-include_lib("eunit/include/eunit.hrl").

backends() ->
    [
        {walking_skeleton_rust_nif, "WALKING_SKELETON_RUST_PATH"},
        {walking_skeleton_zig_nif, "WALKING_SKELETON_ZIG_PATH"}
    ].

manifest_mismatches_are_rejected_before_registration_test() ->
    lists:foreach(
        fun({Raw, PathEnv}) ->
            Path = os:getenv(PathEnv),
            ?assert(is_list(Path)),
            Valid = Raw:load_info(),

            Mutations = [
                {"contract", Valid#{contract => <<"different_contract">>}},
                {"version", Valid#{version => <<"9.9.9">>}},
                {"contract_sha256", Valid#{contract_sha256 => <<"00">>}},
                {"schema", Valid#{schema => 2}},
                {"abi", Valid#{abi => maps:get(abi, Valid) + 1}},
                {"backend", Valid#{backend => <<"other_backend">>}},
                {"raw_module", Valid#{raw_module => <<"other_module_nif">>}},
                {"missing field", maps:remove(abi, Valid)},
                {"wrong field type", Valid#{abi => <<"1">>}},
                {"not a map", [Valid]},
                {"atom load info", not_a_manifest}
            ],

            lists:foreach(
                fun({Label, BadInfo}) ->
                    case Raw:load(Path, BadInfo) of
                        {error, _} ->
                            ok;
                        Other ->
                            ?assertEqual({rejected, Label}, {accepted, Other})
                    end,
                    %% A failed load must leave the module unloaded and its NIF
                    %% functions unavailable. In particular, no resource type may
                    %% have been registered as a side effect.
                    ?assertError(
                        {nif_not_loaded, Raw, Raw, add},
                        Raw:add(1, 2)
                    )
                end,
                Mutations
            ),

            %% After all of the rejected loads, the untouched module can still be
            %% loaded with its real manifest and used normally.
            ?assertEqual(ok, Raw:load(Path)),
            ?assertEqual({ok, 3}, Raw:add(1, 2))
        end,
        backends()
    ).
