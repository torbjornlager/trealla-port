% SPDX-License-Identifier: MIT

:- module(node,
       [ node/1,                 % +Port
         node/2,                 % +Port, :WebSocketHandler
         node/3,                 % +Port, :WebSocketHandler, +Options
         stop_node/1,            % +Port
         stop_node/2,            % +Port, +Options
         node_running/1,         % ?Port
         node_connection_count/2,% +Port, -Count
         set_node_maintenance/2, % +Port, +Boolean
         node_maintenance/2      % +Port, -Boolean
       ]).

:- op(800, xfx, !).
:- op(1000, xfy, if).

/** <module> Node -- simple HTTP endpoint for toplevel queries

Exposes a small HTTP interface for evaluating Prolog goals through a
producer-actor model.  Requests are served at `/call`; the goal and
query options are passed as URL-encoded query parameters.

## Request format {#node-request}

```
GET /call?goal=<Goal>&template=<Template>&offset=<N>&limit=<N>&format=prolog
```

All parameters are URL-percent-encoded Prolog term atoms.  `goal` and
`template` are parsed as a single `Goal+Template` term so that
variables are shared between them (e.g. `goal=member(X,[a,b])&template=X`
correctly binds X in the template to the X in the goal).

Parameters and their defaults:

| Parameter  | Default        | Meaning                                  |
|------------|----------------|------------------------------------------|
| goal       | `''`           | Goal to call                             |
| template   | same as goal   | Term to collect for each solution        |
| offset     | `0`            | Number of solutions to skip              |
| limit      | `1000000000`   | Requested page size (owner-clamped)       |
| format     | `prolog`       | Response format (`prolog` or `json`)     |
| src_text   | empty          | Private source for this computation     |

Empty values for offset or limit are treated as if the parameter were
absent (i.e. the default is used), so URLs like `?offset=&limit=1`
are handled gracefully.

## Response format {#node-response}

The response body is a single Prolog term followed by `.\n`, readable
with `read_term_from_atom/3`:

  - `success(Slice, true).`  -- Slice is a list of Template bindings;
    more solutions exist.
  - `success(Slice, false).` -- Slice is a list of Template bindings;
    this is the final page.
  - `failure.`               -- Goal produced no solutions (for this
    offset/limit window).

## Caching and producer actors {#node-caching}

For paged queries, the server caches *suspended producer actors*
between requests.  A producer actor runs `call(Goal)` and pauses in
`receive({'$request'(C) -> C ! '$http_page_reply'(Pid,sol(Template)) ; '$stop' -> ...})`
after each solution.  Because Trealla's `receive/1` blocks the OS
thread while preserving the complete WAM stack (including all open
choicepoints), the producer's state -- including backtracking
alternatives -- survives across HTTP requests.

When a new request arrives:

1.  The cache is checked for an entry `(GoalId, Offset, ProducerPid,
    Lookahead)`.  A cache hit means there is already a suspended
    producer positioned exactly at Offset with a possible pre-fetched
    solution (Lookahead).
2.  On a cache miss, a fresh producer actor is spawned and the first
    `Offset` solutions are skipped.
3.  Up to `Limit` solutions are collected from the producer.
4.  One extra request is sent to the producer to determine whether
    more solutions exist (the N+1 lookahead probe).
5.  If more exist, the producer is stored back in the cache at
    `Offset + length(Slice)` together with the extra solution as a lookahead.

The cache is bounded by `cache_size/1` (default 100). When it exceeds the
limit, the oldest entries are evicted (FIFO) and their producers are stopped.

## HTTP and WebSocket on one port {#node-websocket}

`node(Port)` serves the existing `/call` HTTP endpoint. The
`node(Port, WebSocketHandler)` form additionally enables `/ws`; after a
successful RFC 6455 upgrade it calls `WebSocketHandler(WebSocket, '/ws')`.
Accepted HTTP and WebSocket connections run in independent tracked detached
threads. `stop_node/1-2` closes the listener and active client streams and
waits for their normal cleanup under a bounded timeout.

## Trealla port notes {#node-trealla}

  - The server uses `library(sockets)` directly so it can hand an upgraded
    stream to the WebSocket protocol instead of closing it after an HTTP
    response. Query parameters and request headers are parsed locally.
  - `library(settings)` is absent; cache_size defaults are plain facts.
  - `compute_answer/5` uses `receive/1` for local producer replies.
    Request scopes reclaim abandoned producers when Prolog cleanup runs;
    no additional receive deadline or disconnect detector is introduced.
  - `predicate_property(..., number_of_clauses(N))` is available since
    Trealla v3.13.4 and is used by the actor source-discovery code.  The
    cache size is still counted directly with `findall/3` and `length/2`.
  - JSON responses use Trinity's named-binding shape and ignore the explicit
    template parameter, as the SWI implementation does.
*/


% A public HTTP request has an independent promise owner. Only the execution
% producer receives this scope; actors spawned by it inherit the namespace.
:- dynamic http_promise_namespace/2.
% Load the client before extending its owner hook: Trealla otherwise sees
% a hook-only rpc module and may leave the client predicates unavailable.
:- use_module(native_thread_control, []).
:- use_module(delivery_order, []).
:- use_module(answer_terms,[check_answer_term/1,finite_query_error/2]).
:- use_module(actor_authority, []).
:- use_module(rpc).
:- use_module(integer_relations,[succ/2]).

:- multifile rpc:hook_promise_owner/1.
rpc:hook_promise_owner(client_namespace(Namespace)) :-
    node:current_http_promise_namespace(Namespace).

current_http_promise_namespace(Namespace) :-
    thread_self(Thread),http_promise_namespace(Thread,Namespace),!.

:- meta_predicate with_http_promise_namespace(0).
with_http_promise_namespace(Goal) :-
    thread_self(Thread),make_ref(Id),Namespace=http_client(Id),
    (current_connection_governance(Principal,_) -> true
    ; Principal=principal(local,[admin])),
    setup_call_cleanup(
        (asserta(http_promise_namespace(Thread,Namespace)),
         actor_authority:open_namespace(Namespace,Principal)),
        call(Goal),
        call_cleanup(retract(http_promise_namespace(Thread,Namespace)),
                     actor_authority:close_namespace(Namespace))).

:- use_module(library(sockets)).
:- use_module(library(json), [json_chars//1]).
:- use_module(json_wire,[decode_json_atom/2]).
:- use_module(http_sessions, [session_route/2, session_request/8, close_sessions/1]).
:- use_module(http_session_identity, [session_owner/5]).
:- use_module(library(uri), [www_form_encode/2]).
:- use_module('./actors.pl').
:- use_module(profile_policy).
:- use_module(auth_policy).
:- use_module(governance_policy).
:- use_module(observability).
:- use_module(node_tokens).
:- use_module(sandbox_policy).
:- use_module(resource_policy).
:- use_module(source_policy).
:- use_module(node_settings, [node_setting/2, register_node_settings/5, forget_node_settings/1,
                              with_node_settings/2]).
:- use_module(ip_policy).
:- use_module('./websocket.pl').
:- use_module(isolation, [execution_goal/2]).

:- meta_predicate(node(+, 2)).
:- meta_predicate(node(+, 2, +)).

:- dynamic connection_governance/4.
:- dynamic connection_answer_terms/2.
:- dynamic node_listener/4.
:- dynamic node_connection/4.
:- dynamic node_connection_stopping/1.
:- dynamic node_connection_closing/1.
:- dynamic node_stopping/1.
:- dynamic node_configuration/7.
:- dynamic node_in_maintenance/1.
:- dynamic node_http_sessions/1.
:- dynamic node_description/2.      % Port, one-line self-description atom

:- catch(mutex_create(_, [alias('$node_lifecycle')]),
         error(permission_error(create, mutex, '$node_lifecycle'), _),
         true).


                /*******************************
                *           SETTINGS          *
                *******************************/

%!  cache_size(-N) is det.
%
%   Maximum number of suspended producer entries kept in the cache.
%   When the cache exceeds this limit the oldest entry is evicted.

cache_size(100).


                /*******************************
                *          URL DECODING       *
                *******************************/

%!  url_decode_chars(+Chars, -Decoded) is det.
%
%   Decode a URL percent-encoded character list.  Recognised sequences:
%
%     - `%XX` -- replaced by the character with hexadecimal code XX.
%     - `+`   -- replaced by a space character.
%     - other -- passed through unchanged.

url_decode_chars(EncodedChars, DecodedChars) :-
    atom_chars(Encoded, EncodedChars),
    www_form_encode(Decoded, Encoded),
    atom_chars(Decoded, DecodedChars).

%!  url_decode(+Chars, -Atom) is det.
%
%   Decode a URL-encoded character list and unify the result with Atom.

url_decode(Chars, Atom) :-
    url_decode_chars(Chars, Decoded),
    atom_chars(Atom, Decoded).


                /*******************************
                *       QUERY PARSING         *
                *******************************/

%!  parse_query(+Path, -Params) is det.
%
%   Extract URL-decoded key=value pairs from a request path such as
%   `"/call?goal=member(X,[a,b])&offset=0"`.  Params is a list of
%   Key=Value atoms, where each Value has been percent-decoded.  If
%   Path contains no `?`, Params is `[]`.

parse_query(Path, Params) :-
    ( split(Path, '?', _, QStr) -> true ; QStr = [] ),
    parse_pairs(QStr, Params).

%!  parse_pairs(+QStr, -Pairs) is det.
%
%   Split a query string character list on `&` separators and decode
%   each `key=value` pair.  If a pair has no `=`, the value is the
%   empty atom.

parse_pairs([], []).
parse_pairs(QStr, [Key=Val | Rest]) :-
    QStr \= [],
    ( split(QStr, '&', Pair, Remaining) -> true ; Pair = QStr, Remaining = [] ),
    ( split(Pair, '=', KChars, VChars) -> true ; KChars = Pair, VChars = [] ),
    atom_chars(Key, KChars),
    url_decode(VChars, Val),
    parse_pairs(Remaining, Rest).


                /*******************************
                *         HTTP SERVER         *
                *******************************/

%!  node(+Port) is det.
%
%   Start the HTTP-only node server on Port. Connections are dispatched to
%   detached threads. Use node/2 to enable the `/ws` upgrade route.

node(Port) :-
    node_server(Port, none, []).

%!  node(+Port, :WebSocketHandler) is det.
%
%   Start the node with a `/ws` WebSocket endpoint on the same listener as
%   `/call`. Each upgraded connection calls
%   `WebSocketHandler(WebSocket, Path)` in its own thread.

node(Port, WebSocketHandler) :-
    node_server(Port, WebSocketHandler, []).

%!  node(+Port, :WebSocketHandler, +Options) is det.
%
%   Options include `profile(Profile)`, `sandbox(Mode)`, `auth(Mode)`,
%   `principal(Id, Capabilities)`, `bearer_token(Id, Token, Capabilities)`,
%   `node_url(PublicURL)`, `tutorial_sections(Sections)`,
%   `description(Text)` (one line in /node_info, at most 160 characters),
%   `ws_allowed_origins(Origins)`, `relations(Patterns)`,
%   `rate_window_seconds(Seconds)`, `max_call_requests_per_window(Count)`,
%   `max_session_spawns_per_window(Count)`,
%   `max_ws_commands_per_window(Count)`, `max_inflight_calls(Count)`,
%   `max_ws_actors_per_principal(Count)`,
%   `log_capacity(Count)`, `audit_log_file(File)`,
%   `max_audit_log_bytes(Bytes)`, `max_audit_log_backups(Count)`,
%   (the last three also accept their SWI names `interaction_log_file/1`,
%   `max_interaction_log_bytes/1`, and `max_interaction_log_backups/1`),
%   `tokens_file(File)` (alias `token_store_file(File)`),
%   `time_limit(Seconds)`, `idle_limit(Seconds)`, `max_actors(Count)`,
%   `max_term_text_bytes(Bytes)`,
%   `max_source_text_bytes(Bytes)`, `max_ws_frame_bytes(Bytes)`, `ssl(true)`,
%   `load_uri_allowed_origins(Origins)`,
%   `load_uri_allowed_ip_ranges(Patterns)`, `source_fetch_timeout(Seconds)`,
%   `max_source_redirects(Count)`, `allow_unverified_https(Boolean)`,
%   `ip_blocklist(Patterns)`, `ip_allowlist(Patterns)`,
%   `trusted_proxy_ranges(Patterns)`, `auto_ban_threshold(Count)`,
%   `auto_ban_window_seconds(Seconds)`, `auto_ban_seconds(Seconds)`,
%   `bind_address(Address)` (default `'0.0.0.0'`),
%   `keyfile(File)`, `certfile(File)`, and `websocket_options(Options)` (for
%   example subprotocol negotiation).  Defaults are `profile(workbench)` and
%   `sandbox(blacklist)`.

node(Port, WebSocketHandler, Options) :-
    node_server(Port, WebSocketHandler, Options).

node_server(Port, WebSocketHandler, Options) :-
    option(http_sessions(HttpSessions), Options, false),
    must_be(boolean, HttpSessions),
    option(profile(Profile0), Options, workbench),
    normalize_profile(Profile0, Profile),
    option(sandbox(Sandbox0), Options, blacklist),
    normalize_sandbox_mode(Sandbox0, Sandbox),
    option(relations(RelationPatterns0), Options, []),
    normalize_relation_patterns(RelationPatterns0, RelationPatterns),
    configure_token_store(Options),
    configure_ip_policy(Options, _IPPolicy),
    configure_auth_policy(Options, AuthPolicy),
    AuthPolicy = auth_config(AuthMode, _, _, _, _, _, WSAllowedOrigins, _),
    configure_governance_policy(Options, _GovernancePolicy),
    configure_resource_policy(Options, _ResourcePolicy),
    configure_source_policy(Options, _SourcePolicy),
    configure_observability(Options, _ObservabilityPolicy),
    node_socket_options(Options, SocketOptions),
    option(websocket_options(WebSocketOptions0), Options, []),
    resource_websocket_options(WebSocketOptions0, WebSocketOptions),
    option(bind_address(BindAddress0), Options, '0.0.0.0'),
    node_bind_address(BindAddress0, BindAddress),
    option(node_url(PublicURL0), Options, none),
    node_public_url(PublicURL0, PublicURL),
    option(tutorial_sections(TutorialSections0), Options, []),
    normalize_metadata_atoms(tutorial_sections, TutorialSections0,
                             TutorialSections),
    option(description(Description0), Options, ''),
    normalize_node_description(Description0, Description),
    socket_server_open(BindAddress:Port, S, SocketOptions),
    setup_call_cleanup(
        ( register_node_listener(Port, S, BindAddress, SocketOptions,
                               Profile, Sandbox, AuthMode, PublicURL,
                               TutorialSections, WSAllowedOrigins),
          retractall(node_description(Port, _)),
          assertz(node_description(Port, Description)),
          ( HttpSessions == true -> assertz(node_http_sessions(Port)) ; true ) ),
        ( format("Node listening on port ~w (profile ~w, sandbox ~w, auth ~w)~n",
                 [Port, Profile, Sandbox, AuthMode]),
          catch(node_loop(Port, S, WebSocketHandler, WebSocketOptions,
                          Profile, Sandbox, RelationPatterns),
                '$node_shutdown', true) ),
        cleanup_node_listener(Port, S)).

node_bind_address(Address, Address) :- atom(Address), Address \== '', !.
node_bind_address(Address, Atom) :-
    is_list(Address), atom_chars(Atom, Address), Atom \== '', !.
node_bind_address(Address, _) :-
    throw(error(domain_error(bind_address, Address), node:node/3)).

node_public_url(none, none) :- !.
node_public_url(URL0, URL) :-
    ( atom(URL0) -> URL1 = URL0
    ; is_list(URL0) -> atom_chars(URL1, URL0)
    ; throw(error(domain_error(node_url, URL0), node:node/3))
    ),
    ( atom_concat(URL, '/', URL1) -> true ; URL = URL1 ),
    ( atom_concat('http://', _, URL) ; atom_concat('https://', _, URL) ), !.
node_public_url(URL, _) :-
    throw(error(domain_error(node_url, URL), node:node/3)).

%   The optional self-description: whitespace collapsed, at most 160
%   characters, '' when absent.
normalize_node_description(Description0, Description) :-
    ( atom(Description0) -> atom_chars(Description0, Chars0)
    ; is_list(Description0) -> Chars0 = Description0
    ; throw(error(type_error(text, Description0), node:node/3))
    ),
    description_words(Chars0, Words),
    atomic_list_concat(Words, ' ', Description),
    atom_length(Description, Length),
    ( Length =< 160 -> true
    ; throw(error(domain_error(node_description, Description0), node:node/3))
    ).

description_words(Chars, Words) :-
    description_skip_space(Chars, Rest),
    ( Rest == [] -> Words = []
    ; description_word(Rest, WordChars, Tail),
      atom_chars(Word, WordChars),
      Words = [Word|More],
      description_words(Tail, More)
    ).

description_skip_space([C|Cs], Rest) :-
    description_space(C), !, description_skip_space(Cs, Rest).
description_skip_space(Cs, Cs).

description_word([C|Cs], [C|Word], Rest) :-
    \+ description_space(C), !, description_word(Cs, Word, Rest).
description_word(Cs, [], Cs).

description_space(' ').
description_space('\t').
description_space('\n').
description_space('\r').

normalize_metadata_atoms(_, [], []) :- !.
normalize_metadata_atoms(Name, Values, Atoms) :-
    must_be(list, Values),
    normalize_metadata_atom_list(Name, Values, Atoms).

normalize_metadata_atom_list(_, [], []).
normalize_metadata_atom_list(Name, [Value0|Values], [Value|Atoms]) :-
    ( atom(Value0) -> Value = Value0
    ; is_list(Value0) -> atom_chars(Value, Value0)
    ; throw(error(domain_error(Name, Value0), node:node/3))
    ),
    normalize_metadata_atom_list(Name, Values, Atoms).

node_socket_options(Options, SocketOptions) :-
    node_copy_option(ssl, Options, [], O1),
    node_copy_option(keyfile, Options, O1, O2),
    node_copy_option(certfile, Options, O2, SocketOptions).

node_copy_option(Name, Options, Input, Output) :-
    Option =.. [Name, _Value],
    ( memberchk(Option, Options) -> append(Input, [Option], Output)
    ; Output = Input
    ).

%!  node_loop(+Port, +ServerSocket, :WebSocketHandler, +WebSocketOptions,
%!            +Profile, +Sandbox, +Relations) is det.
%
%   Accept continuously, starting an independent thread for each HTTP or
%   WebSocket connection.
%
%   Backtrack after each handoff to release temporary listener terms.
%   No bindings escape the batch. The worker has its own copy of the goal
%   and the shared connection registry survives backtracking.

node_loop(Port, S, H, O, Profile, Sandbox, Relations) :-
    ( node_is_stopping(Port)
    -> true
    ; \+ \+ node_batch(1, Port, S, H, O, Profile, Sandbox, Relations),
      node_loop(Port, S, H, O, Profile, Sandbox, Relations)
    ).

node_batch(0, _, _, _, _, _, _, _) :- !.
node_batch(N, Port, S, H, O, Profile, Sandbox, Relations) :-
    ( node_is_stopping(Port)
    -> true
    ; accept_node_connection(Port, S, ReportedPeer, C)
    -> ( node_is_stopping(Port)
       -> safe_close_stream(C)
       ; node_connection_peer(C, ReportedPeer, Peer),
         dispatch_node_connection(Port, C, Peer, H, O, Profile, Sandbox, Relations),
         Next is N - 1,
         node_batch(Next, Port, S, H, O, Profile, Sandbox, Relations)
       )
    ; node_is_stopping(Port)
    -> true
    ; node_batch(N, Port, S, H, O, Profile, Sandbox, Relations)
    ).

accept_node_connection(Port, S, Peer, C) :-
    catch(socket_server_accept(S, Peer, C, [type(binary)]), Error,
          accept_node_error(Port, Error)).

accept_node_error(Port, _) :- node_is_stopping(Port), !, fail.
accept_node_error(_, Error) :-
    format(user_error, "node: accept error: ~q~n", [Error]), fail.

dispatch_node_connection(Port, C, Peer, WebSocketHandler, WebSocketOptions,
                         Profile, Sandbox, RelationPatterns) :-
    make_ref(Key),
    % Publish the native handle before shutdown can snapshot this connection.
    % A fast worker may finish immediately, but cannot unregister until this
    % handoff releases the lifecycle mutex.
    catch(actor_thread_options(
              [detached(true),at_exit(node:node_connection_exit(Key,C))],
              ThreadOptions),
          Error,(safe_close_stream(C),throw(Error))),
    with_mutex('$node_lifecycle',
      ( node_stopping(Port)
      -> safe_close_stream(C)
      ; assertz(node_connection(Port,Key,C,pending)),
        catch(thread_create(
                node_serve_tracked(Port, Key, C, Peer, WebSocketHandler,
                                   WebSocketOptions, Profile, Sandbox,
                                   RelationPatterns), Thread, ThreadOptions),
              Error,
              (retractall(node_connection(Port,Key,_,_)),
               safe_close_stream(C),throw(Error))),
        retractall(node_connection(Port,Key,_,_)),
        assertz(node_connection(Port,Key,C,Thread))
      )).

node_serve_tracked(Port, Key, C, Peer, WebSocketHandler, WebSocketOptions,
                   Profile, Sandbox, RelationPatterns) :-
    setup_call_cleanup(
        true,
        with_node_settings(Port,
            node_serve(Port, C, Peer, WebSocketHandler, WebSocketOptions,
                       Profile, Sandbox, RelationPatterns)),
        node_connection_exit(Key,C)).

node_connection_exit(Key, Stream) :-
    % One owner-side close, protected against a shutdown signal arriving
    % between closing the stream and withdrawing its lifecycle record.
    sig_atomic(
      ( with_mutex('$node_lifecycle',
          (node_connection(_,Key,Stream,_),
           \+ node_connection_closing(Key),
           assertz(node_connection_closing(Key))))
      -> safe_close_stream(Stream),unregister_node_connection(Key)
      ; true
      )).

node_connection_shutdown(Key, Stream) :-
    node_connection_exit(Key, Stream),
    throw('$node_connection_shutdown').

% Recover the normalized peer recorded on the accepted stream and retain the
% public accept result as a compatibility fallback.
node_connection_peer(Stream, _Reported, Address:Port) :-
    catch('$peer_addr'(Stream, Address, Port), _, fail), !.
node_connection_peer(_, Reported, Reported).

node_serve(Port, C, Peer, WebSocketHandler, WebSocketOptions, Profile, Sandbox,
           RelationPatterns) :-
    catch(handle_connection(Port, C, Peer, WebSocketHandler, WebSocketOptions,
                            Profile, Sandbox, RelationPatterns), Error,
          report_node_connection_error(Port, Error)).

report_node_connection_error(Port, _) :- node_is_stopping(Port), !.
report_node_connection_error(_, Error) :-
    format(user_error, "node: error handling request: ~q~n", [Error]).


                 /*******************************
                 *       NODE LIFECYCLE         *
                 *******************************/

register_node_listener(Port, S, BindAddress, SocketOptions,
                       Profile, Sandbox, AuthMode, PublicURL,
                       TutorialSections, WSAllowedOrigins) :-
    ( memberchk(ssl(true), SocketOptions) -> SSL = true ; SSL = false ),
    node_self_url(PublicURL, BindAddress, Port, SSL, SelfURL),
    with_mutex('$node_lifecycle',
        ( retractall(node_stopping(Port)),
          retractall(node_in_maintenance(Port)),
          retractall(node_configuration(Port, _, _, _, _, _, _)),
          assertz(node_configuration(Port, Profile, Sandbox, AuthMode,
                                     PublicURL, TutorialSections,
                                     WSAllowedOrigins)),
          retractall(node_listener(Port, _, _, _)),
          assertz(node_listener(Port, S, BindAddress, SSL)),
          register_node_settings(Port,SelfURL,Profile,Sandbox,AuthMode) )).

cleanup_node_listener(Port, S) :-
    safe_close_server(S),
    close_node_connections(Port),
    retractall(node_http_sessions(Port)),
    close_sessions(Port),
    with_mutex('$node_lifecycle',
        ( retractall(node_listener(Port, _, _, _)),
          retractall(node_stopping(Port)),
          retractall(node_in_maintenance(Port)),
          retractall(node_configuration(Port, _, _, _, _, _, _)),
          retractall(node_description(Port, _)),
          forget_node_settings(Port) )).

register_node_connection(Port, Key, Stream) :-
    with_mutex('$node_lifecycle',
               assertz(node_connection(Port, Key, Stream, pending))).

set_node_connection_thread(Key, Thread) :-
    with_mutex('$node_lifecycle',
        ( retract(node_connection(Port, Key, Stream, pending))
        -> assertz(node_connection(Port, Key, Stream, Thread))
        ; true
        )).

unregister_node_connection(Key) :-
    with_mutex('$node_lifecycle',
               (retractall(node_connection(_, Key, _, _)),
                retractall(node_connection_stopping(Key)),
                retractall(node_connection_closing(Key)))).

node_running(Port) :-
    with_mutex('$node_lifecycle', node_listener(Port, _, _, _)).

node_connection_count(Port, Count) :-
    with_mutex('$node_lifecycle',
        ( findall(Key, node_connection(Port, Key, _, _), Keys),
          length(Keys, Count) )).

%!  set_node_maintenance(+Port, +Boolean) is det.
%
%   Enter or leave drain mode. Existing work is left alone; new `/call` and
%   `/ws` execution requests receive 503 while readiness reports not-ready.

set_node_maintenance(Port, Boolean) :-
    must_be(integer, Port), must_be(boolean, Boolean),
    ( node_running(Port) -> true
    ; throw(error(existence_error(node, Port), node:set_node_maintenance/2))
    ),
    with_mutex('$node_lifecycle', set_node_maintenance_locked(Port, Boolean)).

set_node_maintenance_locked(Port, true) :-
    ( node_in_maintenance(Port) -> true ; assertz(node_in_maintenance(Port)) ).
set_node_maintenance_locked(Port, false) :-
    retractall(node_in_maintenance(Port)).

node_maintenance(Port, Boolean) :-
    with_mutex('$node_lifecycle',
        ( node_in_maintenance(Port) -> Boolean = true ; Boolean = false )).

node_accepting_work(Port) :-
    node_running(Port),
    \+ node_is_stopping(Port),
    node_maintenance(Port, false).

node_is_stopping(Port) :-
    with_mutex('$node_lifecycle', node_stopping(Port)).

%!  stop_node(+Port) is det.
%
%   Stop accepting new connections, close every tracked client socket, and
%   wait up to five seconds for detached handlers to run their cleanup.

stop_node(Port) :- stop_node(Port, [timeout(5)]).

%!  stop_node(+Port, +Options) is det.
%
%   `timeout(Seconds)` bounds the drain wait. A timeout leaves shutdown
%   requested and raises `resource_error(node_shutdown_timeout(Port, Count))`.

stop_node(Port, Options) :-
    must_be(integer, Port), must_be(list, Options),
    option(timeout(Timeout0), Options, 5),
    node_shutdown_timeout(Timeout0, Timeout),
    begin_node_shutdown(Port, Wake, Connections),
    stop_node_connections(Connections),
    ( nonvar(Wake) -> wake_node_listener(Wake, Port)
    ; true
    ),
    get_time(Now), Deadline is Now + Timeout,
    wait_node_shutdown(Port, Deadline).

node_shutdown_timeout(Value, Value) :- number(Value), Value >= 0, !.
node_shutdown_timeout(Value, _) :-
    throw(error(domain_error(node_shutdown_timeout, Value), node:stop_node/2)).

begin_node_shutdown(Port, Wake, Connections) :-
    with_mutex('$node_lifecycle',
        ( ( node_listener(Port, _, BindAddress, SSL)
          -> Wake = wake(BindAddress, SSL),
             ( node_in_maintenance(Port) -> true
             ; assertz(node_in_maintenance(Port)) ),
             ( node_stopping(Port) -> true ; assertz(node_stopping(Port)) )
          ; Wake = _
          ),
          findall(connection(Stream, Thread),
                  node_connection(Port, _, Stream, Thread), Connections) )).

wake_node_listener(wake(BindAddress, SSL), Port) :-
    % Cross-thread listener close still does not release this accept loop in
    % the v3.13.10 application build. A local connection lets the owner
    % observe the stop flag and close its own listener. Match TLS so the
    % accept can finish.
    listener_wake_address(BindAddress, Address),
    listener_wake_options(SSL, Options),
    ( catch(socket_client_open(Address:Port, Stream, Options), _, fail)
    -> safe_close_stream(Stream)
    ; true
    ).

listener_wake_address('0.0.0.0', '127.0.0.1') :- !.
listener_wake_address(Address, Address).

listener_wake_options(true, [ssl(true),type(binary)]).
listener_wake_options(false, [type(binary)]).

close_node_connections(Port) :-
    with_mutex('$node_lifecycle',
        findall(connection(Stream, Thread),
                node_connection(Port, _, Stream, Thread), Connections)),
    stop_node_connections(Connections).

stop_node_connections([]).
stop_node_connections([connection(Stream, Thread)|Connections]) :-
    % Both stop_node/2 and listener cleanup drain the same connections. A
    % second native cancellation can interrupt the first one's at_exit hook
    % before it unregisters the connection. Claim each shutdown only once.
    ( claim_node_connection_stop(Stream, Thread, Key)
    -> stop_node_connection(Stream, Thread, Key)
    ; true
    ),
    stop_node_connections(Connections).

claim_node_connection_stop(Stream, Thread, Key) :-
    with_mutex('$node_lifecycle',
        ( node_connection(_, Key, Stream, Thread),
          \+ node_connection_stopping(Key),
          assertz(node_connection_stopping(Key)) )).

stop_node_connection(Stream, pending, Key) :- !,
    node_connection_exit(Key,Stream).
stop_node_connection(Stream, Thread, Key) :-
    % A native cancellation has both a pending read-cancellation flag and a
    % queued thread_exit signal. They can terminate the goal and then its
    % at_exit cleanup separately. An owner-side signal closes and unregisters
    % first; it also interrupts socket reads without that second native exit.
    ( catch(native_thread_control:signal(Thread,node:node_connection_shutdown(Key,Stream)),_,fail)
    -> true
    ; node_connection_exit(Key,Stream)
    ).

safe_close_stream(Stream) :-
    ( catch(close(Stream), _, fail) -> true ; true ).

safe_close_server(Server) :-
    ( catch(socket_server_close(Server), _, fail) -> true ; true ).

wait_node_shutdown(Port, Deadline) :-
    node_connection_count(Port, Count),
    ( \+ node_running(Port), Count =:= 0
    -> true
    ; get_time(Now), Now >= Deadline
    -> throw(error(resource_error(node_shutdown_timeout(Port, Count)),
                   node:stop_node/2))
    ; sleep(0.01), wait_node_shutdown(Port, Deadline)
    ).


%!  handle_connection(+Client, :WebSocketHandler) is det.
%
%   Dispatch `/call` as ordinary HTTP and `/ws` as an RFC 6455 socket
%   handoff. Other paths receive a 404 response.

handle_connection(Port, C, Peer, WebSocketHandler, WebSocketOptions,
                  Profile, Sandbox, RelationPatterns) :-
    node_http_request(C, Method, Path, Ver, Headers),
    ( split(Path, '?', PathPart, _)
    -> true
    ;  PathPart = Path
    ),
    atom_chars(PathAtom, PathPart),
    ( Method == get, PathAtom == '/healthz'
    -> reply_status_json(C, Ver, 200, 'OK', ok)
    ; Method == get, PathAtom == '/version'
    -> handle_version(C, Ver)
    ; Method == get, PathAtom == '/readyz'
    -> handle_readyz(Port, C, Ver)
    ; Method == get, PathAtom == '/node_info'
    -> handle_node_info(Port, C, Ver, Peer, Headers)
    ; Method == get, PathAtom == '/call'
    -> handle_call_route(Port, C, Path, Ver, Peer, Headers,
                         Profile, Sandbox, RelationPatterns)
    ; Method == post, node_http_sessions(Port), session_route(PathAtom, Command)
    -> handle_session_route(Port, C, Ver, Peer, Headers, Profile, Sandbox, Command)
    ; Method == get, PathAtom == '/ws', WebSocketHandler \== none
    -> handle_ws_route(Port, C, Ver, Peer, Headers, WebSocketHandler,
                       WebSocketOptions, Profile, PathAtom)
    ; Method == get, PathAtom == '/metrics'
    -> node_metrics_text(Metrics),
       http_reply(C, Ver, 200, 'OK',
                  'text/plain; version=0.0.4; charset=UTF-8', Metrics)
    ; Method == get, PathAtom == '/admin/runtime'
    -> handle_admin_runtime(C, Ver, Peer, Headers)
    ; memberchk(Method, [get,post,delete]), PathAtom == '/admin/tokens'
    -> handle_admin_tokens(C, Method, Path, Ver, Peer, Headers)
    ; memberchk(Method, [get,post]), PathAtom == '/admin/maintenance'
    -> handle_admin_maintenance(Port, C, Method, Ver, Peer, Headers)
    ;  http_reply(C, Ver, 404, 'Not Found',
                  'text/plain', 'Not found\n')
    ).

handle_session_route(Port, C, Ver, Peer, Headers, Profile, Sandbox, Command) :-
    ( node_accepting_work(Port) ->
        catch(( require_ip_access(Peer, Headers, ClientIP),
                request_principal(Peer, Headers, Principal),
                require_route_access(Principal, Command),
                profile_check_route(Profile, Command) ), Denied, true),
        ( var(Denied) ->
            node_configuration(Port, _, _, _, PublicURL, _, _),
            node_listener(Port, _, BindAddress, SSL),
            node_self_url(PublicURL, BindAddress, Port, SSL, SelfURL),
            session_owner(SelfURL, Principal, Headers, Owner, ResponseHeaders),
            quota_identity(Principal, ClientIP, http, Identity),
            Access = session_access(Owner, Principal, Identity),
            catch(( ( Command == toplevel_spawn ->
                        enforce_session_spawn_rate_limit(Principal, Identity), read_json_request(C, Headers, Fields)
                      ; ( read_session_form(C, Headers, Fields) -> true
                        ; throw(error(invalid_request, node))
                        )
                      ),
                      ( session_request(Port, Access, Profile, Sandbox, Command, Fields, Code, Event) -> true
                      ; Code = 400, Event = error(invalid_request) )
                    ), Error, (session_error_status(Error, Code), Event = error(Error))),
            session_event_json(Event, JSON),
            session_status(Code, Reason),
            reply_json_status(C, Ver, Code, Reason, JSON, ResponseHeaders)
        ; reply_policy_denied(C, Ver, Denied) )
    ; reply_draining(C, Ver) ).

read_session_form(C, Headers, Fields) :-
    memberchk('content-length'-Text, Headers),
    atom_number(Text, Length), integer(Length), Length >= 0,
    current_resource_policy(resource_policy(_,_,_,MaxBytes,_,_)),
    Length =< MaxBytes,
    read_exact_bytes(C, Length, Bytes),
    atom_codes(Atom, Bytes), atom_chars(Atom, Chars),
    parse_pairs(Chars, Fields).

session_error_status(error(rate_limit_exceeded(_,_,_,_), _), 429) :- !.
session_error_status(error(resource_limit_exceeded(_,_,_), _), 429) :- !.
session_error_status(_, 400).

session_status(200, 'OK').
session_status(400, 'Bad Request').
session_status(404, 'Not Found').
session_status(429, 'Too Many Requests').
session_status(504, 'Gateway Timeout').

session_event_json(invalid_prompt_ref(Pid), JSON) :- !,
    node_json_object([type-string_atom(error), pid-number(Pid), code-string_atom(invalid_prompt_ref),
                      data-string_atom('Expected the reference from the current prompt')], JSON).
session_event_json(error(existence_error(http_session, Pid)), JSON) :- !,
    term_json_string(existence_error(http_session, Pid), Text),
    node_json_object([type-string_atom(error), code-string_atom(session_lost),
                      data-string_atom(Text)], JSON).
session_event_json(success(Pid, Rows, More), pairs([Key-Value|Fields])) :- !,
    answer_json(success(Rows, More), pairs(Fields)),
    atom_chars(pid, Chars), Key = string(Chars), Value = number(Pid).
session_event_json(prompt(Pid, Ref, Prompt), JSON) :- !,
    session_text(Prompt, Text),
    node_json_object([type-string_atom(prompt), pid-number(Pid), data-string_atom(Text),
                      prompt_ref-string_atom(Ref)], JSON).
session_event_json(prompt(Pid, Prompt), JSON) :- !,
    session_text(Prompt, Text),
    node_json_object([type-string_atom(prompt), pid-number(Pid), data-string_atom(Text)], JSON).
session_event_json(terminal_io_output(Pid, Value), JSON) :- !,
    actors:terminal_stream_payload(Value, Term, Ending),
    session_text(Term, Text), atom_concat(Text, Ending, Stdout),
    node_json_object([type-string_atom(output), pid-number(Pid), data-string_atom(Text),
                      stdout-string_atom(Stdout)], JSON).
session_event_json(output(Pid, Value), JSON) :- !,
    session_text(Value, Text),
    node_json_object([type-string_atom(output), pid-number(Pid), data-string_atom(Text)], JSON).
session_event_json(halted(Pid, true), JSON) :- !,
    node_json_object([type-string_atom(halted), pid-number(Pid), reply-string_atom(true)], JSON).
session_event_json(error(Pid, Error), JSON) :- !,
    term_json_string(Error, Text),
    node_json_object([type-string_atom(error), pid-number(Pid), data-string_atom(Text)], JSON).
session_event_json(error(Error), JSON) :- !, answer_json(error(Error), JSON).
session_event_json(Event, JSON) :-
    Event =.. [Type, Pid],
    node_json_object([type-string_atom(Type), pid-number(Pid)], JSON).

session_text(Value, Text) :-
    ( atom(Value) -> Text = Value
    ; is_list(Value), catch(atom_chars(Text, Value), _, fail) -> true
    ; term_json_string(Value, Text)
    ).

handle_call_route(Port, C, _Path, Ver, _Peer, _Headers,
                  _Profile, _Sandbox, _RelationPatterns) :-
    \+ node_accepting_work(Port), !,
    reply_draining(C, Ver).
handle_call_route(_Port, C, Path, Ver, Peer, Headers,
                  Profile, Sandbox, RelationPatterns) :-
    catch(( require_ip_access(Peer, Headers, ClientIP),
            request_principal(Peer, Headers, Principal),
            require_route_access(Principal, call),
            profile_check_route(Profile, call) ), RouteError, true),
    ( var(RouteError)
    -> quota_identity(Principal, ClientIP, http, Identity),
       catch(observe_request(
                 Principal, http, call,
                 handle_governed_call(C, Path, Ver, Principal, Identity,
                                      Profile, Sandbox, RelationPatterns)),
             RawError,
             ( normalize_resource_exception(RawError,GovernanceError),
               note_ip_governance_offense(Peer, Headers, GovernanceError),
               reply_call_error(C, Path, Ver, GovernanceError) ))
    ;  audit_principal(Principal, AuditPrincipal),
       observe_rejection(AuditPrincipal, http, call, RouteError),
       reply_policy_denied(C, Ver, RouteError)
    ).

handle_governed_call(C, Path, Ver, Principal, Identity,
                     Profile, Sandbox, RelationPatterns) :-
    enforce_call_request_rate_limit(Principal, Identity),
    effective_profile_for_route(Profile, call, EffectiveProfile),
    with_inflight_call_limit(
        Principal, Identity,
        with_http_promise_namespace(
            handle_call(C, Path, Ver, EffectiveProfile, Sandbox,
                        RelationPatterns))).

handle_ws_route(Port, C, Ver, _Peer, _Headers, _WebSocketHandler,
                _WebSocketOptions, _Profile, _PathAtom) :-
    \+ node_accepting_work(Port), !,
    reply_draining(C, Ver).
handle_ws_route(_Port, C, Ver, Peer, Headers, WebSocketHandler,
                WebSocketOptions, Profile, PathAtom) :-
    catch(( require_ip_access(Peer, Headers, ClientIP),
            ws_require_allowed_origin(Peer, Headers),
            request_principal(Peer, Headers, Principal),
            require_route_access(Principal, ws),
            profile_check_route(Profile, ws) ), Error, true),
    ( var(Error)
    -> quota_identity(Principal, Peer, websocket, Identity),
       setup_call_cleanup(
           set_connection_governance(Principal, Identity, ClientIP),
           ( set_connection_answer_terms(Headers),
             delivery_order:open_stream(Principal, Headers),
             ws_accept(C, Headers, WebSocket, WebSocketOptions),
             setup_call_cleanup(true,
                call(WebSocketHandler, WebSocket, PathAtom),
                websocket:forget_input(C)) ),
           clear_connection_governance)
    ; audit_principal(Principal, AuditPrincipal),
      observe_rejection(AuditPrincipal, websocket, connect, Error),
      reply_policy_denied(C, Ver, Error)
    ).

audit_principal(Principal, Principal) :- nonvar(Principal), !.
audit_principal(_, anonymous([])).

handle_readyz(Port, C, Ver) :-
    ( node_accepting_work(Port)
    -> reply_status_json(C, Ver, 200, 'OK', ready)
    ; reply_status_json(C, Ver, 503, 'Service Unavailable', not_ready)
    ).

reply_status_json(C, Ver, Code, Reason, Status) :-
    node_json_object([status-string_atom(Status)], JSON),
    reply_json_status(C, Ver, Code, Reason, JSON).

handle_version(C, Ver) :-
    ( current_prolog_flag(version_data, trealla(Major, Minor, Patch, _))
    -> format(atom(Runtime), '~w.~w.~w', [Major, Minor, Patch])
    ; Runtime = unknown
    ),
    node_json_object([web_prolog-string_atom('trealla-port'),
                      trealla-string_atom(Runtime),protocol-number(1)], JSON),
    reply_json(C, Ver, JSON).

reply_draining(C, Ver) :-
    node_json_object([type-string_atom(error),
                      error-string_atom('node draining; not accepting new work')],
                     JSON),
    phrase(json_chars(JSON), Chars), atom_chars(Body, Chars),
    http_reply(C, Ver, 503, 'Service Unavailable',
               'application/json; charset=UTF-8', Body,
               ['Retry-After'-'1']).

node_info_admission(Port, Admission) :-
    node_settings:with_node_settings(Port,
      findall(Key-JSONValue,
        ( member(Key,[rate_window_seconds,max_call_requests_per_window,
                      max_session_spawns_per_window,max_ws_commands_per_window,
                      max_inflight_calls,max_sessions_per_principal,
                      max_ws_actors_per_principal]),
          node_settings:node_setting(Key,Value),
          (integer(Value)->JSONValue=number(Value);JSONValue=string_atom(Value)) ), Limits)),
    node_json_object([window_policy-string_atom(fixed),rate_identity-string_atom(principal)|Limits], Admission).

handle_node_info(Port, C, Ver, Peer, Headers) :-
    node_configuration(Port, Profile, Sandbox, AuthMode, PublicURL,
                       TutorialSections, WSAllowedOrigins),
    node_listener(Port, _, BindAddress, SSL),
    node_self_url(PublicURL, BindAddress, Port, SSL, SelfURL),
    ( catch(request_principal(Peer, Headers, Principal), _, fail) -> true
    ; Principal = anonymous([])
    ),
    principal_id(Principal, PrincipalId),
    ( catch(require_route_access(Principal, call), _, fail)
    -> Execution = true
    ; Execution = false
    ),
    node_maintenance(Port, Maintenance),
    json_string_list(['X-Web-Prolog-User','X-Web-Prolog-Principal',
                      'X-Authenticated-User'], IdentityHeaders),
    json_string_list(['X-Web-Prolog-Capabilities','X-Web-Prolog-Caps'],
                     CapabilityHeaders),
    json_string_list(TutorialSections, TutorialSectionsJSON),
    json_string_list(WSAllowedOrigins, WSAllowedOriginsJSON),
    actors:published_service_names(Services),
    json_string_list(Services, ServicesJSON),
    isolation:shared_db_predicates(Predicates),
    findall(Text, (member(PI, Predicates), format(atom(Text), '~w', [PI])), Provides0),
    sort(Provides0, Provides),
    json_string_list(Provides, ProvidesJSON),
    node_info_admission(Port, Admission),
    ( current_prolog_flag(version_data, trealla(Major, Minor, Patch, _))
    -> format(atom(EngineVersion), '~w.~w.~w', [Major, Minor, Patch])
    ; EngineVersion = unknown
    ),
    ( node_description(Port, Description), Description \== ''
    -> DescriptionFields = [description-string_atom(Description)]
    ; DescriptionFields = []
    ),
    InfoFields0 =
        [admission-Admission,self_url-string_atom(SelfURL),
         implementation-string_atom('Trealla Prolog'),
         version-string_atom(EngineVersion),profile-string_atom(Profile),
         auth-string_atom(AuthMode),sandbox-string_atom(Sandbox),
         protocol_version-number(1),auth_boundary-string_atom(trusted_headers),
         trusted_identity_headers-list(IdentityHeaders),
         trusted_capability_headers-list(CapabilityHeaders),
         internal_transport_principal_prefix-string_atom('node:'),
         principal_id-string_atom(PrincipalId),
         principal_execution-boolean(Execution),maintenance-boolean(Maintenance),
         services-list(ServicesJSON),provides-list(ProvidesJSON),self_contained-boolean(true),
         ws_allowed_origins-list(WSAllowedOriginsJSON),
         tutorial_sections-list(TutorialSectionsJSON)],
    append(InfoFields0, DescriptionFields, InfoFields),
    node_json_object(InfoFields, JSON),
    ( node_http_sessions(Port), Execution == true ->
        session_owner(SelfURL, Principal, Headers, _, ResponseHeaders)
    ; ResponseHeaders = []
    ),
    reply_json_status(C, Ver, 200, 'OK', JSON, ResponseHeaders).

node_self_url(PublicURL, _, _, _, PublicURL) :- PublicURL \== none, !.
node_self_url(_, BindAddress, Port, SSL, URL) :-
    ( SSL == true -> Scheme = https ; Scheme = http ),
    ( memberchk(BindAddress, ['0.0.0.0','::']) -> Host = localhost
    ; Host = BindAddress
    ),
    format(atom(URL), '~w://~w:~w', [Scheme, Host, Port]).

handle_admin_runtime(C, Ver, Peer, Headers) :-
    request_principal(Peer, Headers, Principal),
    catch(require_admin_access(Principal), Error, true),
    ( var(Error)
    -> catch(observe_request(Principal, http, admin_runtime,
                             reply_admin_runtime(C, Ver)),
             RuntimeError,
             reply_answer(C, Ver, prolog, error(RuntimeError)))
    ; observe_rejection(Principal, http, admin_runtime, Error),
      reply_policy_denied(C, Ver, Error)
    ).

handle_admin_maintenance(Port, C, Method, Ver, Peer, Headers) :-
    request_principal(Peer, Headers, Principal),
    catch(require_admin_access(Principal), AccessError, true),
    ( var(AccessError)
    -> catch(observe_request(
                 Principal, http, admin_maintenance,
                 admin_maintenance_response(Port, C, Method, Ver, Headers)),
             Error,
             reply_admin_error(C, Ver, Error))
    ; observe_rejection(Principal, http, admin_maintenance, AccessError),
      reply_policy_denied(C, Ver, AccessError)
    ).

admin_maintenance_response(Port, C, get, Ver, _) :- !,
    node_maintenance(Port, Enabled),
    node_json_object([enabled-boolean(Enabled)], JSON),
    reply_json(C, Ver, JSON).
admin_maintenance_response(Port, C, post, Ver, Headers) :-
    read_json_request(C, Headers, JSON),
    ( node_json_field(JSON, enabled, boolean(Enabled)),
      memberchk(Enabled, [true,false])
    -> set_node_maintenance(Port, Enabled)
    ; throw(error(domain_error(maintenance_field, enabled),
                  node:handle_admin_maintenance/7))
    ),
    node_json_object([enabled-boolean(Enabled)], Response),
    reply_json(C, Ver, Response).

require_admin_access(Principal) :-
    ( principal_has_capability(Principal, admin) -> true
    ; Principal = anonymous(_)
    -> throw(error(authentication_required(admin_runtime),
                   context(node:require_admin_access/1,
                           'admin endpoint requires authentication')))
    ; principal_id(Principal, Id),
      throw(error(authorization_error(Id, admin),
                  context(node:require_admin_access/1,
                          'principal lacks the admin capability')))
    ).

reply_admin_runtime(C, Ver) :-
    node_runtime_json(JSON),
    http_reply(C, Ver, 200, 'OK', 'application/json; charset=UTF-8', JSON).

handle_admin_tokens(C, Method, Path, Ver, Peer, Headers) :-
    request_principal(Peer, Headers, Principal),
    catch(require_admin_access(Principal), AccessError, true),
    ( var(AccessError)
    -> admin_token_operation(Method, Operation),
       catch(observe_request(
                 Principal, http, Operation,
                 admin_tokens_response(C, Method, Path, Ver, Headers)),
             Error,
             reply_admin_error(C, Ver, Error))
    ; observe_rejection(Principal, http, admin_tokens, AccessError),
      reply_policy_denied(C, Ver, AccessError)
    ).

admin_token_operation(get, admin_token_list).
admin_token_operation(post, admin_token_issue).
admin_token_operation(delete, admin_token_revoke).

admin_tokens_response(C, get, _, Ver, _) :- !,
    current_tokens(Tokens), tokens_json(Tokens, TokensJSON),
    node_json_object([tokens-list(TokensJSON)], JSON),
    reply_json(C, Ver, JSON).
admin_tokens_response(C, post, _, Ver, Headers) :- !,
    read_json_request(C, Headers, JSON),
    admin_issue_fields(JSON, Principal, Capabilities, Options),
    issue_token(Principal, Capabilities, Options, FullToken),
    atomic_list_concat([wp,Id,_], '_', FullToken),
    current_tokens(Tokens), tokens_json(Tokens, TokensJSON),
    node_json_object([token-string_atom(FullToken),id-string_atom(Id),
                      tokens-list(TokensJSON)], Response),
    reply_json(C, Ver, Response).
admin_tokens_response(C, delete, Path, Ver, _) :-
    parse_query(Path, Params),
    ( memberchk(id=Id, Params), Id \== '' -> true
    ; throw(error(domain_error(token_field, id), node:handle_admin_tokens/6))
    ),
    ( revoke_token(Id) -> Revoked = true ; Revoked = false ),
    current_tokens(Tokens), tokens_json(Tokens, TokensJSON),
    node_json_object([revoked-boolean(Revoked),id-string_atom(Id),
                      tokens-list(TokensJSON)], Response),
    reply_json(C, Ver, Response).

read_json_request(C, Headers, JSON) :-
    ( memberchk('content-length'-LengthAtom, Headers),
      catch(atom_number(LengthAtom, Length), _, fail),
      integer(Length), Length > 0
    -> true
    ; throw(error(domain_error(content_length, missing),
                  node:handle_admin_tokens/6))
    ),
    current_resource_policy(resource_policy(_,_,_,MaxBytes,_,_)),
    ( Length =< MaxBytes -> true
    ; throw(error(resource_error(input_size(admin_json,Length,MaxBytes)), node))
    ),
    read_exact_bytes(C, Length, Codes), atom_codes(Body, Codes),
    ( decode_json_atom(Body, JSON) -> true
    ; throw(error(syntax_error(json), node:handle_admin_tokens/6))
    ).

read_exact_bytes(_, 0, []) :- !.
read_exact_bytes(Stream, Count, [Byte|Bytes]) :-
    get_byte(Stream, Byte),
    ( Byte >= 0 -> true
    ; throw(error(unexpected_eof, node:handle_admin_tokens/6))
    ),
    Next is Count-1, read_exact_bytes(Stream, Next, Bytes).

admin_issue_fields(JSON, Principal, Capabilities, Options) :-
    ( node_json_text(JSON, principal, Principal), Principal \== '' -> true
    ; throw(error(domain_error(token_field, principal),
                  node:handle_admin_tokens/6))
    ),
    ( node_json_field(JSON, capabilities, CapabilityValue)
    -> ( CapabilityValue = list(Values), json_atom_list(Values, Capabilities)
       -> true
       ; throw(error(domain_error(token_field, capabilities),
                     node:handle_admin_tokens/6)) )
    ; Capabilities = [execute]
    ),
    admin_issue_options(JSON, Options).

admin_issue_options(JSON, Options) :-
    ( node_json_field(JSON, expires_in, ExpiryValue)
    -> ( ExpiryValue = number(Seconds)
       -> Options = [expires_in(Seconds)|Rest]
       ; throw(error(domain_error(token_field, expires_in),
                     node:handle_admin_tokens/6)) )
    ; Rest = Options
    ),
    ( node_json_field(JSON, label, LabelValue)
    -> ( LabelValue = string(LabelChars), atom_chars(Label, LabelChars)
       -> Rest = [label(Label)]
       ; throw(error(domain_error(token_field, label),
                     node:handle_admin_tokens/6)) )
    ; Rest = []
    ).

json_atom_list([], []).
json_atom_list([string(Chars)|Values], [Atom|Atoms]) :-
    atom_chars(Atom, Chars), json_atom_list(Values, Atoms).

tokens_json([], []).
tokens_json([token_info(Id,Principal,Caps,Created,Expires,Used,Revoked,Label)|Tokens],
            [JSON|JSONTokens]) :-
    json_string_list(Caps, CapsJSON),
    node_json_object([id-string_atom(Id),principal_id-string_atom(Principal),
                      capabilities-list(CapsJSON),created_at-number(Created),
                      expires_at-number(Expires),last_used_at-number(Used),
                      revoked-boolean(Revoked),label-string_atom(Label)], JSON),
    tokens_json(Tokens, JSONTokens).

json_string_list([], []).
json_string_list([Atom|Atoms], [string(Chars)|Values]) :-
    atom_chars(Atom, Chars), json_string_list(Atoms, Values).

node_json_field(pairs(Pairs), Key, Value) :-
    atom_chars(Key, KeyChars), memberchk(string(KeyChars)-Value, Pairs).

node_json_text(JSON, Key, Atom) :-
    node_json_field(JSON, Key, string(Chars)), atom_chars(Atom, Chars).

node_json_object(Fields, pairs(Pairs)) :- node_json_fields(Fields, Pairs).
node_json_fields([], []).
node_json_fields([Key-Value0|Fields], [string(KeyChars)-Value|Pairs]) :-
    atom_chars(Key, KeyChars), node_json_value(Value0, Value),
    node_json_fields(Fields, Pairs).

node_json_value(string_atom(Atom), string(Chars)) :- !, atom_chars(Atom, Chars).
node_json_value(Value, Value).

reply_json(C, Ver, JSON) :-
    reply_json_status(C, Ver, 200, 'OK', JSON).

reply_json_status(C, Ver, Code, Reason, JSON) :-
    reply_json_status(C, Ver, Code, Reason, JSON, []).

reply_json_status(C, Ver, Code, Reason, JSON, Headers) :-
    phrase(json_chars(JSON), Chars), atom_chars(Body, Chars),
    http_reply(C, Ver, Code, Reason, 'application/json; charset=UTF-8', Body, Headers).

reply_admin_error(C, Ver, Error) :-
    format(atom(Body), '~q.\n', [error(Error)]),
    http_reply(C, Ver, 400, 'Bad Request',
               'text/plain; charset=UTF-8', Body).

set_connection_governance(Principal, Identity, ClientIP) :-
    thread_self(Thread),
    retractall(connection_governance(Thread, _, _, _)),
    assertz(connection_governance(Thread, Principal, Identity, ClientIP)).

clear_connection_governance :-
    delivery_order:close_stream,
    thread_self(Thread),
    retractall(connection_governance(Thread, _, _, _)),
    retractall(connection_answer_terms(Thread, _)).

% Match SWI's header opt-in. This is representation metadata, not authority.
set_connection_answer_terms(Headers) :-
    thread_self(Thread),
    (memberchk('x-web-prolog-protocol'-_, Headers) -> Enabled=true ; Enabled=false),
    retractall(connection_answer_terms(Thread, _)),
    assertz(connection_answer_terms(Thread, Enabled)).

current_connection_answer_terms(Enabled) :-
    thread_self(Thread),connection_answer_terms(Thread,Enabled),!.

current_connection_governance(Principal, Identity) :-
    thread_self(Thread),
    connection_governance(Thread, Principal, Identity, _), !.

current_connection_client_ip(ClientIP) :-
    thread_self(Thread),
    connection_governance(Thread, _, _, ClientIP), !.

note_ip_governance_offense(Peer, Headers,
                           error(rate_limit_exceeded(_,_,_,_), _)) :- !,
    catch(record_ip_offense(Peer, Headers), _, true).
note_ip_governance_offense(_, _, _).

reply_policy_denied(C, Ver, Error) :-
    Error = error(authentication_required(_), _), !,
    format(atom(Body), '~q.\n', [error(Error)]),
    http_reply(C, Ver, 401, 'Unauthorized',
               'text/plain; charset=UTF-8', Body,
               ['WWW-Authenticate'-'Bearer realm="web-prolog"']).
reply_policy_denied(C, Ver, Error) :-
    reply_profile_denied(C, Ver, Error).

reply_governance_denied(C, Ver,
                        error(rate_limit_exceeded(Id, Resource, Limit, Window),
                              Context)) :- !,
    Error = error(rate_limit_exceeded(Id, Resource, Limit, Window), Context),
    format(atom(Body), '~q.\n', [Error]),
    format(atom(RetryAfter), '~w', [Window]),
    http_reply(C, Ver, 429, 'Too Many Requests',
               'text/plain; charset=UTF-8', Body,
               ['Retry-After'-RetryAfter]).
reply_governance_denied(C, Ver,
                        error(resource_limit_exceeded(Id, Resource, Limit),
                              Context)) :- !,
    Error = error(resource_limit_exceeded(Id, Resource, Limit), Context),
    format(atom(Body), '~q.\n', [Error]),
    http_reply(C, Ver, 429, 'Too Many Requests',
               'text/plain; charset=UTF-8', Body).
reply_governance_denied(C, Ver, Error) :-
    reply_answer(C, Ver, prolog, error(Error)).

reply_call_error(C, Path, Ver, Error) :-
    parse_query(Path, Params), param(format, Params, Format, prolog),
    ( memberchk(wire_goal=_, Params), typed_call(Params, _)
    -> reply_answer(C, Ver, typed(swi_text_1), error(Error))
    ; Format == json
    -> reply_json_call_error(C, Ver, Error)
    ; reply_governance_denied(C, Ver, Error)
    ).

reply_json_call_error(C, Ver, Error) :-
    Error = error(rate_limit_exceeded(_,_,_,Window), _), !,
    answer_json(error(Error), JSON),
    phrase(json_chars(JSON), Chars), atom_chars(Body, Chars),
    format(atom(RetryAfter), '~w', [Window]),
    http_reply(C, Ver, 429, 'Too Many Requests',
               'application/json; charset=UTF-8', Body,
               ['Retry-After'-RetryAfter]).
reply_json_call_error(C, Ver, Error) :-
    Error = error(resource_limit_exceeded(_,_,_), _), !,
    answer_json(error(Error), JSON),
    reply_json_status(C, Ver, 429, 'Too Many Requests', JSON).
reply_json_call_error(C, Ver, Error) :-
    reply_answer(C, Ver, json, error(Error)).

reply_profile_denied(C, Ver, Error) :-
    format(atom(Body), '~q.\n', [error(Error)]),
    http_reply(C, Ver, 403, 'Forbidden',
               'text/plain; charset=UTF-8', Body).


%!  node_http_request(+Stream, -Method, -Path, -Version, -Headers) is det.
%
%   Parse one HTTP/1.x request without consuming bytes past the header block.
%   Header names are normalized to lowercase atoms for ws_accept/3.

node_http_request(Stream, Method, Path, Version, Headers) :-
    node_http_line(Stream, RequestLine),
    atom_codes(RequestAtom, RequestLine),
    atomic_list_concat([Method0, Target, HTTPVersion], ' ', RequestAtom),
    node_downcase_atom(Method0, Method),
    atom_concat('HTTP/', Version, HTTPVersion),
    atom_chars(Target, Path),
    node_http_headers(Stream, Headers).

node_http_headers(Stream, Headers) :-
    node_http_line(Stream, Line),
    ( Line == [] -> Headers = []
    ; node_http_header(Line, Header),
      Headers = [Header|Rest],
      node_http_headers(Stream, Rest)
    ).

node_http_header(Codes, Name-Value) :-
    append(NameCodes, [0':|RawValue], Codes),
    node_trim_space(RawValue, ValueCodes),
    atom_codes(Name0, NameCodes), node_downcase_atom(Name0, Name),
    atom_codes(Value, ValueCodes).

node_http_line(Stream, Line) :-
    get_byte(Stream, Byte),
    ( Byte =:= -1 -> throw(error(unexpected_eof, node_http_request/5))
    ; Byte =:= 13 ->
        get_byte(Stream, LF),
        ( LF =:= 10 -> Line = []
        ; throw(error(bad_http_line_ending, node_http_request/5)) )
    ; Line = [Byte|Rest], node_http_line(Stream, Rest)
    ).

node_trim_space(Codes, Trimmed) :-
    node_drop_space(Codes, Left), reverse(Left, Reversed),
    node_drop_space(Reversed, ReversedTrimmed), reverse(ReversedTrimmed, Trimmed).

node_drop_space([C|Cs], Rest) :- (C =:= 32 ; C =:= 9), !,
    node_drop_space(Cs, Rest).
node_drop_space(Cs, Cs).

node_downcase_atom(Atom, Lower) :-
    atom_codes(Atom, Codes), node_lower_codes(Codes, LowerCodes),
    atom_codes(Lower, LowerCodes).

node_lower_codes([], []).
node_lower_codes([C|Cs], [L|Ls]) :-
    ( C >= 65, C =< 90 -> L is C + 32 ; L = C ),
    node_lower_codes(Cs, Ls).


%!  handle_call(+Client, +Path, +Ver) is det.
%
%   Parse the query parameters from Path, evaluate the goal, and
%   send the answer back as an HTTP response.
%
%   `goal` and `template` are concatenated as `(Goal)+(Template)` and
%   read as a single term so that variables are shared between them.
%   Empty `offset` and `limit` values default to 0 and 1000000000
%   respectively (atom_number/2 throws syntax_error on the empty atom).

handle_call(C, Path, Ver) :-
    handle_call(C, Path, Ver, isobase, blacklist, []).

handle_call(C, Path, Ver, Profile, Sandbox, RelationPatterns) :-
    parse_query(Path, Params),
    call_request(Params, GoalAtom, TemplateAtom, Format),
    param(offset,   Params, OffsetAtom,   '0'),
    param(limit,    Params, LimitAtom,    ''),
    param(src_text, Params, SourceText, ''),
    param(timeout,  Params, TimeoutAtom,  ''),
    http_requested_timeout(TimeoutAtom, RequestedTimeout),
    forall(member(once=Value,Params),http_once_value(Value,_)),
    param(once, Params, OnceValue, false),
    http_once_value(OnceValue,Once),
    check_term_text_size(goal, GoalAtom),
    check_term_text_size(template, TemplateAtom),
    (OffsetAtom == '' -> Offset = 0         ; atom_number(OffsetAtom, Offset)),
    (LimitAtom  == '' -> Limit = all
    ; atom_number(LimitAtom, RequestedLimit),
      effective_solution_limit(RequestedLimit, Limit)),
    ( integer(Offset), Offset >= 0 -> true
    ; throw(error(domain_error(offset, Offset), node:handle_call/6)) ),
    % Parse Goal and Template as a single term so variables are shared
    atomic_list_concat(['(',GoalAtom,')+(',TemplateAtom,')'], QTAtom),
    read_term_from_atom(QTAtom, Goal+Template0, [variable_names(Bindings0)]),
    response_template(Format, Template0, Bindings0, Template),
    profile_check_goal(Profile, Goal, RelationPatterns),
    prepare_http_goal(Sandbox, Profile, Goal, SourceText, ExecutionGoal, Source),
    compute_answer(ExecutionGoal, Template, Offset, Limit, Once, Source,
                   RequestedTimeout, Answer),
    reply_answer(C, Ver, Format, Answer).

% A typed request must never fall back to executing a legacy goal. Keep the
% internal response selector distinct from any user-supplied format atom.
call_request(Params, Goal, Template, Format) :-
    ( ( memberchk(wire_goal=_, Params) ; memberchk(term_codec=_, Params) )
    -> ( typed_call(Params, Goal) ->
          Format = typed(swi_text_1),
          param(template, Params, Template, Goal),
          check_wire_value(goal, Goal),
          check_wire_value(template, Template)
       ; throw(error(domain_error(typed_call, Params), node:handle_call/6)) )
    ; param(goal, Params, Goal, ''), param(template, Params, Template, Goal),
      param(format, Params, Format, prolog)
    ).

typed_call(Params, Goal) :-
    findall(G, member(wire_goal=G, Params), [Goal]),
    findall(C, member(term_codec=C, Params), [swi_text_1]),
    findall(F, member(format=F, Params), [prolog]),
    \+ memberchk(goal=_, Params).

% Trealla has no distinct SWI string value. Reject one even when nested or
% empty, before source loading or execution. Let the reader distinguish a
% string token from double quotes embedded in a quoted atom. Source text
% retains the ordinary Web Prolog character-list convention.
check_wire_value(Field, Text) :-
    sub_atom(Text, _, _, _, '"'), !,
    check_term_text_size(Field, Text),
    read_term_from_atom(Text, Term, [double_quotes(chars)]),
    read_term_from_atom(Text, Other, [double_quotes(atom)]),
    ( Term =@= Other -> true
    ; throw(error(representation_error(peer_string), node:handle_call/6)) ).
check_wire_value(_, _).

% The `timeout` parameter may only lower the owner's execution limit, as on
% SWI and GNU. The first occurrence counts; a negative value means 0.
http_requested_timeout('', none) :- !.
http_requested_timeout(Atom, Timeout) :-
    (   catch(atom_number(Atom, Number), _, fail), number(Number)
    ->  Timeout is max(0, Number)
    ;   throw(error(type_error(number, Atom), node:handle_call/6))
    ).

% Source-free runtime guards use an HTTP execution context while retaining
% user database scope. Source-bearing queries use the same
% admission/rewrite and private namespace loader as public actor creation.
% Carry source and admission policy separately into the cache identity;
% never key on the fresh private module name or load request source into user.
prepare_http_goal(Sandbox, Profile, Goal, '', ExecutionGoal, none) :- !,
    sandbox_prepare_goal(Sandbox, Profile, http_context, Goal, ExecutionGoal).
prepare_http_goal(Sandbox, Profile, Goal, Text, Prepared,
                  source(Sandbox,Profile,Text,Options)) :-
    stateless_source_declarations_only(Text),
    sandbox_prepare_spawn(Sandbox,Profile,actor_context,Goal,[src_text(Text)],
                          Prepared,Options).

% Source sent with a stateless call may declare predicates but may not run
% goals while it loads: a stateless call has one goal, the query. Every
% engine refuses any other directive with the same error, whatever the
% sandbox mode. Syntax errors are left to the loader to report.
stateless_source_declarations_only(Text) :-
    ( catch(sandbox_policy:source_text_terms(Text, Terms), error(syntax_error(_), _), fail)
    -> stateless_source_terms(Terms)
    ; true ).

stateless_source_terms([]).
stateless_source_terms([Term|Terms]) :-
    ( nonvar(Term), Term = (:- Directive)
    -> ( nonvar(Directive),
         ( Directive = dynamic(_) ; Directive = multifile(_) ; Directive = discontiguous(_) )
       -> true
       ; throw(error(permission_error(load, directive, Directive),
                     node:stateless_source_declarations_only/1)) )
    ; true ),
    stateless_source_terms(Terms).

% Called only by the sandbox adapter after its ordinary admission/rewrite.
run_http_query(Goal) :- call(Goal).

http_once_value(true,true) :- !.
http_once_value(false,false) :- !.
http_once_value(Value,_) :-
    throw(error(domain_error(boolean,Value),node:handle_call/6)).

response_template(json, _, Bindings0, json_bindings(Bindings)) :- !,
    named_bindings(Bindings0, Bindings).
response_template(_, Template, _, Template).

named_bindings([], []).
named_bindings([Name=Value|Bindings], Named) :-
    ( anonymous_variable_name(Name)
    -> Named = Rest
    ; Named = [Name=Value|Rest]
    ),
    named_bindings(Bindings, Rest).

anonymous_variable_name(Name) :-
    atom_chars(Name, ['_'|_]).


%!  param(+Key, +Params, -Val, +Default) is det.
%
%   Look up Key in the Params list (a list of Key=Value pairs).
%   Unifies Val with the associated value, or with Default if Key is
%   absent.

param(Key, Params, Val, Default) :-
    ( member(Key=Val, Params) -> true ; Val = Default ).


                /*******************************
                *        HTTP REPLIES         *
                *******************************/

%!  http_reply(+Client, +Ver, +Code, +Status, +CType, +Body) is det.
%
%   Write a minimal HTTP response to Client.  Ver is the HTTP version
%   string (e.g. `"1.1"`).  Body is written with `~w` so it must be
%   an atom or number.
%
%   Note: CType and Body must be atoms (not double-quoted char lists).
%   Trealla's double-quoted strings are char lists; passing one to `~w`
%   would produce list notation in the response.

http_reply(C, Ver, Code, Status, CType, Body) :-
    http_reply(C, Ver, Code, Status, CType, Body, []).

http_reply(C, Ver, Code, Status, CType, Body, ExtraHeaders) :-
    atom_codes(Body, BodyCodes), node_utf8_encode(BodyCodes, BodyBytes),
    length(BodyBytes, Length),
    http_extra_headers(ExtraHeaders, ExtraHeaderText),
    format(atom(Header),
           'HTTP/~w ~w ~w\r\nContent-Type: ~w\r\nContent-Length: ~w\r\n~wConnection: close\r\n\r\n',
           [Ver, Code, Status, CType, Length, ExtraHeaderText]),
    atom_codes(Header, HeaderBytes),
    node_write_bytes(C, HeaderBytes), node_write_bytes(C, BodyBytes),
    flush_output(C).

http_extra_headers([], '').
http_extra_headers([Name-Value|Headers], Text) :-
    format(atom(Line), '~w: ~w\r\n', [Name, Value]),
    http_extra_headers(Headers, Rest),
    atom_concat(Line, Rest, Text).

node_write_bytes(_, []).
node_write_bytes(Stream, [B|Bs]) :-
    put_byte(Stream, B), node_write_bytes(Stream, Bs).

node_utf8_encode([], []).
node_utf8_encode([C|Cs], Bytes) :-
    node_utf8_code(C, Head), append(Head, Rest, Bytes),
    node_utf8_encode(Cs, Rest).

node_utf8_code(C, [C]) :- C =< 127, !.
node_utf8_code(C, [B1,B2]) :- C =< 2047, !,
    B1 is 192 \/ (C >> 6), B2 is 128 \/ (C /\ 63).
node_utf8_code(C, [B1,B2,B3]) :- C =< 65535, !,
    B1 is 224 \/ (C >> 12), B2 is 128 \/ ((C >> 6) /\ 63),
    B3 is 128 \/ (C /\ 63).
node_utf8_code(C, [B1,B2,B3,B4]) :-
    B1 is 240 \/ (C >> 18), B2 is 128 \/ ((C >> 12) /\ 63),
    B3 is 128 \/ ((C >> 6) /\ 63), B4 is 128 \/ (C /\ 63).

%!  reply_answer(+Client, +Ver, +Format, +Answer) is det.
%
%   Format and send an answer term. Prolog terms are written with `~q`
%   so they round-trip through `read_term_from_atom/3`; JSON uses the
%   Trinity `{type,data,more}` response shape with named binding objects.

reply_answer(C, Ver, typed(swi_text_1), Answer) :- !,
    % Keep bracket notation, including for packed character lists. Trealla's
    % ignore_ops(true) would emit '.'/2 compounds on modern SWI.
    write_term_to_atom(Text, Answer,
        [quoted(true), double_quotes(false), numbervars(false)]),
    format(atom(Body), "% swi_text_1\n~w.\n", [Text]),
    http_reply(C, Ver, 200, 'OK', 'text/plain; charset=UTF-8', Body).
reply_answer(C, Ver, prolog, Answer) :- !,
    format(atom(AnswerAtom), "~q.\n",
           [Answer]),   % quoted so it round-trips through read_term_from_atom
    http_reply(C, Ver, 200, 'OK', 'text/plain; charset=UTF-8', AnswerAtom).
reply_answer(C, Ver, json, Answer) :- !,
    answer_json(Answer, JSON),
    reply_json(C, Ver, JSON).
reply_answer(_, _, Format, _) :-
    throw(error(domain_error(response_format, Format), node:reply_answer/4)).

answer_json(success(Rows0, More), JSON) :-
    answer_json_rows(Rows0, Rows),
    node_json_object([type-string_atom(success),data-list(Rows),
                      more-boolean(More)], JSON).
answer_json(failure, JSON) :-
    node_json_object([type-string_atom(failure)], JSON).
answer_json(error(Error), JSON) :-
    term_json_string(Error, ErrorString),
    node_json_object([type-string_atom(error),data-string_atom(ErrorString)], JSON).

answer_json_rows([], []).
answer_json_rows([json_bindings(Bindings)|Rows], [JSON|JSONRows]) :-
    binding_json_fields(Bindings, Fields),
    node_json_object(Fields, JSON),
    answer_json_rows(Rows, JSONRows).

binding_json_fields(Bindings, Fields) :-
    binding_json_fields_(Bindings, Bindings, Fields).

binding_json_fields_([], _, []).
binding_json_fields_([Name=Value|Bindings], VarNames,
                     [Name-string_atom(Text)|Fields]) :-
    named_term_json_string(Value, VarNames, Text),
    binding_json_fields_(Bindings, VarNames, Fields).

named_term_json_string(Term, NamedVars, Text) :-
    % Match SWI's binding serializer: retain query-variable names and render
    % variables introduced only inside an answer term as anonymous.
    term_variables(Term, Variables),
    anonymous_variable_names(Variables, NamedVars, AnonymousVars),
    append(NamedVars, AnonymousVars, VariableNames),
    write_term_to_atom(Text, Term, [quoted(true),
                                     variable_names(VariableNames)]).

anonymous_variable_names([], _, []).
anonymous_variable_names([Var|Vars], NamedVars, Names) :-
    ( named_variable(Var, NamedVars)
    -> Names = Rest
    ; Names = ['_'=Var|Rest]
    ),
    anonymous_variable_names(Vars, NamedVars, Rest).

named_variable(Var, [_Name=Value|_]) :-
    var(Value), Var == Value, !.
named_variable(Var, [_|Bindings]) :-
    named_variable(Var, Bindings).

term_json_string(Term, Text) :-
    format(atom(Text), '~q', [Term]).


                /*******************************
                *       ANSWER COMPUTATION    *
                *******************************/

%!  compute_answer(+Goal, +Template, +Offset, +Limit, -Answer) is det.
%
%   Compute one page of answers using the producer-actor model.  If a
%   producer actor for this goal/template is cached at exactly Offset,
%   resume it -- the actor's WAM stack (and all of Goal's choicepoints)
%   are preserved across pages, so expensive computations (e.g.
%   sleep/1) are not repeated.  Otherwise spawn a fresh producer,
%   skipping the first Offset solutions.
%
%   After collecting Limit solutions, one extra `'$request'` is sent to
%   the producer to determine whether more solutions exist (N+1 lookahead
%   probe):
%
%     - If the producer replies `sol(Extra)`, there are more solutions.
%       The producer is stored in the cache at `Offset+Limit` with
%       `lookahead(Extra)`, and `Answer = success(Slice, true)`.
%     - If the producer replies `eos`, the stream is exhausted.
%       `Answer = success(Slice, false)` (or `failure` if Slice=[]).

% A journal entry precedes both thread creation and cache removal. Cleanup
% checks the cache and the most recent claimant under the same mutex, so an
% interruption between publication and scope exit cannot reclaim a handed-off
% continuation (including one already checked out by the next request).
:- dynamic http_page_claim/2.
:- multifile actors:hook_spawn_reserved/2.
:- catch(mutex_create(_, [alias('$http_page_cache')]),
         error(permission_error(create, mutex, '$http_page_cache'), _), true).
:- meta_predicate with_http_page_scope(-,0).
:- meta_predicate with_http_page_deadline(0), with_http_page_deadline(+,0).

actors:hook_spawn_reserved(Pid, _) :-
    nb_current('$http_starting_page', Scope),
    with_mutex('$http_page_cache', assertz(node:http_page_claim(Pid,Scope))).

with_http_page_scope(Scope, Goal) :-
    make_ref(Scope),
    setup_call_cleanup(true,
      catch(once(Goal), Error,
        (catch(close_http_page_scope(Scope),_,true),throw(Error))),
      close_http_page_scope(Scope)).

close_http_page_scope(Scope) :-
    findall(Pid,http_page_claim(Pid,Scope),Pids),
    close_http_page_producers(Pids,Scope).
close_http_page_producers([],_).
close_http_page_producers([Pid|Pids],Scope) :-
    with_mutex('$http_page_cache',
      (findall(Owner,http_page_claim(Pid,Owner),Owners),
       (append(_,[Scope],Owners), \+cache(_,_,Pid,_) -> Stop=true;Stop=false))),
    (Stop==true -> stop_http_page_producer(Pid);true),
    with_mutex('$http_page_cache',retractall(http_page_claim(Pid,Scope))),
    close_http_page_producers(Pids,Scope).

stop_http_page_producer(Pid) :-
    (actor_terminating -> exit(Pid,kill)
    ; setup_call_cleanup(monitor(Pid,Ref),
        (exit(Pid,kill),receive({down(Pid,Ref,_) -> true}),
         drain_http_page_replies(Pid)),
        demonitor(Ref,[flush]))).

% The termination notification is a barrier: no later reply can be sent by
% this producer. Leave application messages and other producers' replies alone.
drain_http_page_replies(Pid) :-
    receive({'$http_page_reply'(Pid,_) -> drain_http_page_replies(Pid)},
            [timeout(0)]).

checkout_http_page(Scope,Gid,Offset,Pid,Lookahead) :-
    with_mutex('$http_page_cache',
      (once(cache(Gid,Offset,Pid,Lookahead)),
       catch((assertz(http_page_claim(Pid,Scope)),
              once(retract(cache(Gid,Offset,Pid,Lookahead)))),Error,
         % If removal has not happened, the cache still owns the producer.
         % Retire this provisional claim before another request can resume it.
         ((cache(Gid,Offset,Pid,Lookahead)
           -> retractall(http_page_claim(Pid,Scope));true),throw(Error))))).

% Complete ownership transfer before trimming. Recover the handoff if
% interrupted just after insertion, while the mutex still excludes checkout
% and eviction by other requests.
publish_http_page(Scope,Gid,Offset,Pid,Lookahead) :-
    with_http_page_scope(Evictions,
      (with_mutex('$http_page_cache',
        (catch((assertz(cache(Gid,Offset,Pid,Lookahead)),
              retractall(http_page_claim(Pid,Scope))),Error,
         ((cache(Gid,Offset,Pid,Lookahead)
           -> retractall(http_page_claim(Pid,Scope));true),throw(Error))),
         trim_cache_owned(Evictions))),
       close_http_page_scope(Evictions))).

spawn_http_page_producer(Scope,Goal,Template,Pid) :-
    spawn_http_page_producer(Scope,Goal,Template,infinite,Pid).

spawn_http_page_producer(Scope,Goal,Template,Maximum,Pid) :-
    spawn_http_page_producer(Scope,Goal,Template,Maximum,none,Pid).

spawn_http_page_producer(Scope,Goal,Template,Maximum,Source,Pid) :-
    (nb_current('$http_starting_page',Previous) -> Saved=some(Previous);Saved=none),
    setup_call_cleanup(true,
      (nb_setval('$http_starting_page',Scope),spawn_http_producer(Goal,Template,Maximum,Source,Pid)),
      (Saved=some(Value) -> nb_setval('$http_starting_page',Value)
      ; nb_delete('$http_starting_page'))).

spawn_http_producer(Goal,Template,Maximum,Pid) :-
    spawn_http_producer(Goal,Template,Maximum,none,Pid).

spawn_http_producer(Goal,Template,Maximum,source(_,_,_,SourceOptions),Pid) :-
    Options=[link(false),'$entry_context'(caller)|SourceOptions],
    (current_http_promise_namespace(Namespace) ->
        actors:spawn_scoped(node:run_http_producer(Goal,Template,Maximum),
                            Pid,Options,Namespace,public)
    ; actors:spawn_runtime(node:run_http_producer(Goal,Template,Maximum),
                           Pid,Options)).
spawn_http_producer(Goal,Template,Maximum,none,Pid) :-
    (current_http_promise_namespace(Namespace) ->
        actors:spawn_scoped(node:run_http_producer(Goal,Template,Maximum),Pid,
                            [link(false),'$entry_context'(caller)],Namespace,public)
    ; spawn(run_http_producer(Goal,Template,Maximum),Pid,[link(false)])).

% The request/cache scope owns termination. In particular, do not let normal
% actor/module destruction after eos/error race with its monitored stop operation.
run_http_producer(Goal,Template,Maximum) :-
    run_goal_producer_guarded(Goal,Template,Maximum),
    receive({'$stop' -> true}).

compute_answer(Goal, Template, Offset, Limit, Answer) :-
    compute_answer(Goal, Template, Offset, Limit, false, Answer).

% The internal sixth argument is supplied by validated HTTP once handling.
compute_answer(Goal, Template, Offset, Limit, Once, Answer) :-
    compute_answer(Goal,Template,Offset,Limit,Once,none,Answer).

compute_answer(Goal,Template,Offset,Limit,Once,Source,Answer) :-
    compute_answer(Goal,Template,Offset,Limit,Once,Source,none,Answer).

compute_answer(Goal,Template,Offset,Limit,Once,Source,RequestedTimeout,Answer) :-
    with_http_page_scope(Scope,
      with_http_page_deadline(RequestedTimeout,
        compute_request_answer(Scope,Goal,Template,Offset,Limit,Once,Source,Answer))).

% A one-slice request never checks out or publishes an ordinary continuation.
% Bound the producer too: it normally evaluates ahead of its next request.
compute_request_answer(Scope,Goal,Template,Offset,Limit,true,Source,Answer) :-
    (Limit == all -> Maximum = infinite ; Maximum is Offset+Limit),
    spawn_http_page_producer(Scope,Goal,Template,Maximum,Source,Pid),
    self(Self),
    stream_skip(Pid,Self,Offset,Ended),
    (Ended==true -> Slice=[];stream_collect(Pid,Self,Limit,none,Slice,_Completion)),
    % once(true) delivers the collected first slice and discards its pending
    % ordinary exception, just as SWI's apply_once_answer/3 does. Exceptions
    % before the first solution still escape stream_collect/7 immediately.
    (   Slice == []
    ->  Answer = failure
    ;   Answer = success(Slice, false)
    ).
compute_request_answer(Scope,Goal,Template,Offset,Limit,false,Source,Answer) :-
    compute_owned_answer(Scope,Goal,Template,Offset,Limit,Source,Answer).

% The request timer spans startup/checkout, skipping, collection and lookahead.
% It is independent of the producer's per-answer timer and is disarmed before
% the surrounding request scope reclaims an abandoned producer. Response
% serialization/writing happens after compute_answer/5 has returned.
with_http_page_deadline(Goal) :-
    with_http_page_deadline(none, Goal).

with_http_page_deadline(RequestedTimeout, Goal) :-
    current_resource_policy(Policy),policy_time_limit(Policy,OwnerLimit),
    requested_time_limit(OwnerLimit, RequestedTimeout, TimeLimit),
    setup_call_cleanup(create_resource_timer(TimeLimit,Timer),
      catch(once(Goal),Error,
        (http_page_deadline_error(Error,Public),throw(Public))),
      disarm_resource_timer(Timer)).

requested_time_limit(Limit, none, Limit) :- !.
requested_time_limit(infinite, Requested, Requested) :- !.
requested_time_limit(Owner, Requested, Limit) :- Limit is min(Owner, Requested).

http_page_deadline_error(Error,Public) :-
    (Error==time_limit_exceeded
    ; Error=error(Type,_),nonvar(Type),functor(Type,time_limit_exceeded,2)),!,
    normalize_resource_exception(Error,Public).
http_page_deadline_error(Error,Error).

compute_owned_answer(Scope,Goal,Template,Offset,Limit,Answer) :-
    compute_owned_answer(Scope,Goal,Template,Offset,Limit,none,Answer).

compute_owned_answer(Scope,Goal,Template,Offset,Limit,Source,Answer) :-
    http_goal_id(Goal,Template,Source,Gid),
    self(Self),
    (   checkout_http_page(Scope,Gid, Offset, ProducerPid, Lookahead)
    ->  true                            % resume suspended producer
    ;   spawn_http_page_producer(Scope,Goal,Template,infinite,Source,ProducerPid),
        (Offset > 0 -> stream_skip(ProducerPid, Self, Offset) ; true),
        Lookahead = none
    ),
    stream_collect(ProducerPid, Self, Limit, Lookahead, Slice, Completion),
    (   Completion = pending_error(Error)
    ->  publish_next_http_page(Scope, Gid, Offset, ProducerPid,
                               Slice, pending_error(Error), Answer)
    ;   Completion == true
    ->  (Slice == [] -> Answer = failure ; Answer = success(Slice, false))
    ;   % Probe for one extra solution to set the More flag accurately
        ProducerPid ! '$request'(Self),
        receive({
            '$http_page_reply'(ProducerPid,sol(Extra)) ->
                publish_next_http_page(Scope, Gid, Offset, ProducerPid,
                                       Slice, lookahead(Extra), Answer)
            ; '$http_page_reply'(ProducerPid,eos) ->
                (Slice == [] -> Answer = failure ; Answer = success(Slice, false))
            ; '$http_page_reply'(ProducerPid,producer_error(Error)) ->
                publish_next_http_page(Scope, Gid, Offset, ProducerPid,
                                       Slice, pending_error(Error), Answer)
        })
    ).

publish_next_http_page(Scope, Gid, Offset, Pid, Slice, Lookahead, success(Slice, true)) :-
    length(Slice, Count),
    NextOffset is Offset + Count,
    publish_http_page(Scope, Gid, NextOffset, Pid, Lookahead).


%!  run_goal_producer(+Goal, +Template) is det.
%
%   Replies carry the private '$http_page_reply'(ProducerPid,Payload)
%   envelope; sol/eos/producer_error below describe its payload only.
%   Actor body for a solution producer.  Calls Goal via backtracking;
%   after each solution it pauses in receive waiting for either:
%
%     - `'$request'(C)` -- send `sol(Template)` to C, then fail to
%       backtrack to the next solution.
%     - `'$stop'`       -- throw `'$prod_stop'` to terminate cleanly.
%
%   When Goal is exhausted the `fail` at the end of the conjunction
%   causes the overall `call(Goal),...,fail` to fail, entering the
%   else branch which waits for the next `'$request'(C)` and replies
%   `eos`.  Subsequent requests for `'$request'` after `eos` will
%   block forever; the caller must not send more requests after
%   receiving `eos`.

run_goal_producer(Goal, Template) :-
    current_resource_policy(Policy),
    policy_time_limit(Policy, TimeLimit),
    set_http_resource_timer(none),
    setup_call_cleanup(
        arm_http_timer(TimeLimit),
        catch(
        (   execution_goal(Goal, ExecutionGoal),
            call_with_policy_inference_limit(ExecutionGoal),
            producer_solution_wait(Template, TimeLimit),
            fail                        % backtrack for next solution
        ;   producer_eos_wait
        ),
        '$prod_stop',
        true),
        disarm_http_timer).

producer_solution_wait(Template, TimeLimit) :-
    check_answer_term(Template),
    self(Pid),
    disarm_http_timer,
    receive({
        '$request'(C) ->
            C ! '$http_page_reply'(Pid,sol(Template)),
            producer_delivered,
            arm_http_timer(TimeLimit)
        ; '$stop' -> throw('$prod_stop')
    }).

% Actor-local state survives backtracking without copying a mutable cell
% through receive's clause body. Ordinary producers have no finite budget.
% At the boundary, wait without backtracking until the owner retires us.
producer_delivered :-
    (nb_current('$http_solution_budget',Left) ->
        (Left=:=1 -> producer_eos_wait,throw('$prod_stop')
        ; Next is Left-1,nb_setval('$http_solution_budget',Next))
    ; true).

producer_eos_wait :-
    self(Pid),
    disarm_http_timer,
    receive({
        '$request'(C) -> C ! '$http_page_reply'(Pid,eos)
        ; '$stop' -> throw('$prod_stop')
    }).

arm_http_timer(TimeLimit) :-
    create_resource_timer(TimeLimit, Timer),
    set_http_resource_timer(Timer).

disarm_http_timer :-
    ( nb_current('$http_resource_timer', Timer) -> true ; Timer = none ),
    ( Timer == none -> true
    ; disarm_resource_timer(Timer),
      set_http_resource_timer(none)
    ).

set_http_resource_timer(Timer) :-
    nb_setval('$http_resource_timer', Timer).

% Execute a producer while preserving exceptions as a reply to the next
% outstanding page request.  Public sandbox runtime guards can reject a goal
% only after variables become concrete, so dropping an actor exception here
% would otherwise leave the HTTP worker blocked forever.
run_goal_producer_guarded(Goal, Template) :-
    catch(run_goal_producer(Goal, Template), Error0,
          ( producer_control_exception(Error0) -> throw(Error0)
          ; finite_query_error(Error0, FiniteError),
            normalize_resource_exception(FiniteError, Error),
            producer_error_reply(Error) )).

run_goal_producer_guarded(Goal, Template, Maximum) :-
    (Maximum==infinite -> true;nb_setval('$http_solution_budget',Maximum)),
    run_goal_producer_guarded(Goal,Template).

% Execution time/inference limits remain ordinary error replies. Actor
% termination must escape instead of waiting for another page request.
producer_control_exception(actor_exit).
producer_control_exception('$abort_goal').
producer_control_exception('$resource_idle').
producer_control_exception(unwind(_)).

producer_error_reply(Error) :-
    self(Pid),
    receive({
        '$request'(C) -> C ! '$http_page_reply'(Pid,producer_error(Error))
        ; '$stop' -> true
    }).


%!  stream_collect(+Pid, +Self, +N, +Lookahead, -Slice, -Exhausted) is det.
%
%   Collect at most N solutions from producer Pid into Slice (in the
%   original solution order).  Lookahead is `none` or `lookahead(T)`
%   for a pre-fetched solution from the previous page's probe.
%   Exhausted = true if the producer sent `eos` before N solutions were
%   collected. A pending_error(Error) keeps a nonempty slice available
%   before the exception is delivered on the next request.

stream_collect(Pid, Self, N, Lookahead, Slice, Exhausted) :-
    stream_collect_(Pid, Self, N, Lookahead, [], RevSlice, Exhausted),
    reverse(RevSlice, Slice).

%!  stream_collect_(+Pid, +Self, +N, +Lookahead, +Acc, -RevSlice, -Exhausted)
%
%   Accumulator-based worker for stream_collect/6.  Builds solutions
%   in reverse order (prepending to Acc); stream_collect/6 reverses at
%   the end.  Clause order:
%
%   1. N=0: limit reached; stop (not exhausted).
%   2. Lookahead=eos: stream already reported exhausted; stop.
%   3. Lookahead=lookahead(T): consume the pre-fetched solution first.
%   4. none + live producer: send '$request', wait for sol/eos.

stream_collect_(_, _, 0, _, Acc, Acc, false) :- !.
stream_collect_(_, _, _, eos, Acc, Acc, true) :- !.
stream_collect_(_, _, _, pending_error(Error), _, _, _) :- !, throw(Error).
stream_collect_(Pid, Self, N, lookahead(T), Acc, List, Exh) :- !,
    remaining_page_limit(N, N1),
    stream_collect_(Pid, Self, N1, none, [T|Acc], List, Exh).
stream_collect_(Pid, Self, N, none, Acc, List, Exh) :-
    (N == all -> true ; N > 0),
    Pid ! '$request'(Self),
    receive({
        '$http_page_reply'(Pid,sol(T)) ->
            remaining_page_limit(N, N1),
            stream_collect_(Pid, Self, N1, none, [T|Acc], List, Exh)
        ; '$http_page_reply'(Pid,eos) ->
            List = Acc, Exh = true
        ; '$http_page_reply'(Pid,producer_error(Error)) ->
            ( Acc == [] -> throw(Error)
            ; N == all -> throw(Error)
            % A cyclic answer cannot cross the actor boundary safely, even
            % when once would discard an ordinary pending exception.
            ; Error = error(representation_error(cyclic_term),_) -> throw(Error)
            ; List = Acc, Exh = pending_error(Error) )
    }).

remaining_page_limit(all, all) :- !.
remaining_page_limit(N, N1) :- N1 is N - 1.


%!  stream_skip(+Pid, +Self, +N) is det.
%
%   Discard the first N solutions from producer Pid.  Used when no
%   cached producer is available at the requested offset and solutions
%   must be skipped by re-running Goal from scratch.  `eos` before N
%   solutions terminates silently (the subsequent stream_collect/6 will
%   immediately see an empty producer and return an empty slice).

stream_skip(_, _, 0) :- !.
stream_skip(Pid, Self, N) :-
    N > 0,
    Pid ! '$request'(Self),
    receive({
        '$http_page_reply'(Pid,sol(_)) -> N1 is N - 1, stream_skip(Pid, Self, N1)
        ; '$http_page_reply'(Pid,eos) -> true
        ; '$http_page_reply'(Pid,producer_error(Error)) -> throw(Error)
    }).

% One-slice requests must not ask an exhausted producer for another reply.
stream_skip(_,_,0,false) :- !.
stream_skip(Pid,Self,N,Ended) :-
    N>0,Pid ! '$request'(Self),
    receive({
        '$http_page_reply'(Pid,sol(_)) ->
            Next is N-1,stream_skip(Pid,Self,Next,Ended)
        ; '$http_page_reply'(Pid,eos) -> Ended=true
        ; '$http_page_reply'(Pid,producer_error(Error)) -> throw(Error)
    }).


                /*******************************
                *            CACHE            *
                *******************************/

:- dynamic(cache/4).   % cache(GoalId, Offset, ProducerPid, Lookahead)


% Separate source context cannot be supplied by impersonating a goal term.
% Retain the historical key for source-free requests and include the admitted
% source and policy for private-source continuations.
http_goal_id(Goal,Template,none,Gid) :- goal_id(Goal-Template,Gid).
http_goal_id(Goal,Template,source(Mode,Profile,Text,_),Gid) :-
    goal_id(http_source(Goal,Template,Mode,Profile,Text),Gid).

%!  goal_id(+GoalTemplate, -Gid) is det.
%
%   Compute a ground hash key from a Goal-Template pair.  Variables are
%   replaced by numbered terms (via numbervars/3 on a copy) so that
%   structurally identical goals with different variable names hash the
%   same way, and different goal shapes hash differently.

goal_id(GoalTemplate, Gid) :-
    copy_term(GoalTemplate, GT0),
    numbervars(GT0, 0, _),
    term_hash(GT0, Gid).


%!  cache_retract(+Gid, +Offset, -Pid, -Lookahead) is semidet.
%
%   Remove and return the cache entry for (Gid, Offset), if one exists.
%   Fails if no matching entry is found.

cache_retract(Gid, Offset, Pid, Lookahead) :-
    with_mutex('$http_page_cache',once(retract(cache(Gid, Offset, Pid, Lookahead)))).


%!  cache_update(+Gid, +Offset, +Pid, +Lookahead) is det.
%
%   Store a new cache entry for (Gid, Offset) and trim the cache if it
%   exceeds cache_size/1.

cache_update(Gid, Offset, Pid, Lookahead) :-
    with_http_page_scope(Evictions,
      (with_mutex('$http_page_cache',
         (assertz(cache(Gid, Offset, Pid, Lookahead)),
          trim_cache_owned(Evictions))),
       close_http_page_scope(Evictions))).


%!  trim_cache is det.
%
%   Evict cache entries until the cache size is within the limit.
%   Entries are evicted in insertion order (oldest first) because
%   assertz/retract maintain FIFO ordering.
%
%   Claim producers before removing entries under the checkout mutex. Stop
%   them outside the mutex, with the same unwind protection as page requests.
%   A concurrent checkout either owns its producer first or misses the evicted
%   entry; eviction never stops a producer already handed to another request.

trim_cache :-
    with_http_page_scope(Scope,
      (with_mutex('$http_page_cache',trim_cache_owned(Scope)),
       close_http_page_scope(Scope))).

trim_cache_owned(Scope) :-
    cache_size(Size),
    findall(_, cache(_, _, _, _), Entries),
    length(Entries, Count),
    (   Count > Size
    ->  once(cache(Gid, Offset, Pid, Lookahead)),
        assertz(http_page_claim(Pid,Scope)),
        once(retract(cache(Gid, Offset, Pid, Lookahead))),
        trim_cache_owned(Scope)
    ;   true
    ).
