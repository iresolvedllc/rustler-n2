%% Test-only NIF wrapper for the zig_nif surface probe. Not generated and not
%% contract-driven: the probe has no load manifest to validate, so the load
%% info is opaque.
-module(zig_nif_probe).
-export([load/1, load/2, probe_integer_value/1, probe_binary_slice/1,
         probe_copy_binary/1, probe_resource_new/1, probe_resource_get/1,
         probe_resource_add/2, probe_resource_close/1,
         probe_resource_live_count/0, probe_make_terms/0,
         probe_map_binary_equals/3, probe_map_int_equals/3, probe_sleep_dirty/1]).

%% Load an already-built native artifact into this module.
%% Path has no platform suffix; erlang:load_nif/2 appends it.
-spec load(string()) -> ok | {error, term()}.
load(Path) -> load(Path, []).

-spec load(string(), term()) -> ok | {error, term()}.
load(Path, LoadInfo) when is_list(Path) ->
    erlang:load_nif(Path, LoadInfo).

probe_integer_value(_Term) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_integer_value}).

probe_binary_slice(_Data) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_binary_slice}).

probe_copy_binary(_Data) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_copy_binary}).

probe_resource_new(_Initial) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_resource_new}).

probe_resource_get(_Resource) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_resource_get}).

probe_resource_add(_Resource, _Delta) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_resource_add}).

probe_resource_close(_Resource) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_resource_close}).

probe_resource_live_count() ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_resource_live_count}).

probe_make_terms() ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_make_terms}).

probe_map_binary_equals(_Map, _Key, _Expected) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_map_binary_equals}).

probe_map_int_equals(_Map, _Key, _Expected) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_map_int_equals}).

probe_sleep_dirty(_Milliseconds) ->
    erlang:nif_error({nif_not_loaded, ?MODULE, probe_sleep_dirty}).
