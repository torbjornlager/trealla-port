% SPDX-License-Identifier: MIT

/** <module> Integration drivers for native Web Prolog distribution */

:- use_module(distribution).
:- use_module('./actors.pl').
:- use_module('./websocket.pl').

:- op(200, xfx, @).

cross_runtime_actor_contract_test(Port) :-
    distribution_url(Port, URL),
    remote_node_open(URL, Node),
    cross_first_exit_test(Node),
    cross_reserved_control_test(Node),
    cross_one_sided_receive_test(Node),
    cross_dead_monitor_test(Node),
    cross_demonitor_test(Node),
    cross_remote_link_test(URL),
    remote_node_close(Node),
    format('Trealla -> remote actor semantic contracts: ok~n').

cross_first_exit_test(Node) :-
    remote_spawn(Node, call_cleanup(exit(first),exit(second)), Pid,
                 [monitor(true),link(false)]),
    receive({down(Pid, _, first) -> true},
            [timeout(5),on_timeout(fail)]).

cross_reserved_control_test(Node) :-
    remote_spawn(Node, catch(exit(reserved),_,true), Pid,
                 [monitor(true),link(false)]),
    receive({down(Pid, _, reserved) -> true},
            [timeout(5),on_timeout(fail)]).

cross_one_sided_receive_test(Node) :-
    self(Client),
    remote_spawn(Node,
                 receive({offer(tea) -> Client ! specialized ;
                          offer(Value) -> Client ! observed(Value)}),
                 Pid, [monitor(true),link(false)]),
    remote_send(Node, Pid, offer(_)),
    receive({observed(Value) -> var(Value)},
            [timeout(5),on_timeout(fail)]),
    receive({down(Pid, _, true) -> true},
            [timeout(5),on_timeout(fail)]).

cross_dead_monitor_test(Node) :-
    remote_spawn(Node, true, Pid, [monitor(true),link(false)]),
    receive({down(Pid, _, true) -> true},
            [timeout(5),on_timeout(fail)]),
    monitor(Pid, Ref),
    receive({down(Pid, Ref, no_process) -> true},
            [timeout(5),on_timeout(fail)]).

cross_demonitor_test(Node) :-
    remote_spawn(Node, receive({finish -> true}), Pid, [link(false)]),
    monitor(Pid, Ref),
    demonitor(Ref, [flush]),
    remote_send(Node, Pid, finish),
    sleep(0.1),
    receive({down(Pid, Ref, _) -> fail},
            [timeout(0),on_timeout(true)]).

cross_remote_link_test(URL) :-
    self(Self),
    spawn(cross_link_parent(URL, Self), Parent, [link(false)]),
    receive({linked_child(Parent, Child) -> true},
            [timeout(5),on_timeout(fail)]),
    monitor(Child, Ref),
    Parent ! release_parent,
    receive({down(Child, Ref, kill) -> true},
            [timeout(5),on_timeout(fail)]).

cross_link_parent(URL, Parent) :-
    spawn(receive({never -> true}), Child, [node(URL)]),
    self(Self),
    Parent ! linked_child(Self, Child),
    receive({release_parent -> true}).

distribution_toplevel_test(Port) :-
    format(atom(URL), 'ws://127.0.0.1:~w/ws', [Port]),
    remote_node_open(URL, Node),
    remote_toplevel_spawn(Node, Pid, [session(true)]),
    remote_toplevel_call(Node, Pid, member(X, [a,b,c]),
                         [template(X),limit(2)]),
    receive({success(Pid, [a,b], true) -> true},
            [timeout(2),on_timeout(fail)]),
    remote_toplevel_next(Node, Pid),
    receive({success(Pid, [c], false) -> true},
            [timeout(2),on_timeout(fail)]),
    remote_toplevel_halt(Node, Pid),
    receive_halted(Pid),
    remote_node_close(Node),
    format('Trealla distributed toplevel test: ok~n').

canonical_outbound_test(Port) :-
    distribution_url(Port, URL), remote_node_open(URL, Node),
    setup_call_cleanup(remote_toplevel_spawn(Node,Pid,[session(true)]),
        canonical_outbound_session(Node,Pid),
        (remote_toplevel_halt(Node,Pid),receive_halted(Pid),remote_node_close(Node))),
    format('Trealla canonical outbound answers on ~w: ok~n',[Port]).

sync_outbound_test(Port) :-
    sync_diagnostic_stage(outbound_start(Port)),
    distribution_url(Port,URL),remote_node_open(URL,Node),
    setup_call_cleanup(remote_toplevel_spawn(Node,P,[session(true)]),
        sync_outbound_session(Node,P),
        (remote_toplevel_halt(Node,P),receive_halted(P),remote_node_close(Node))),
    format('Trealla synchronous outbound on ~w: ok~n',[Port]).

sync_connection_loss_fixture_test(Port) :-
    format(atom(URL),'ws://127.0.0.1:~w/sync-close',[Port]),remote_node_open(URL,Node),
    remote_toplevel_spawn(Node,P,[session(true)]),
    catch(remote_toplevel_next_synch(Node,P,_,[timeout(3)]),Error,true),
    Error==toplevel_down(connection_closed),
    writeln('Synchronous peer disconnect wakes and cleans the wait: ok').

sync_outbound_session(Node,P) :-
    sync_diagnostic_stage(rich_answer(P)),
    remote_toplevel_call_synch(Node,P,L='$VAR'(1),Rich,
        [template(row(pair(X,X),pair(Y,Z),L)),timeout(3)]),
    Rich=success(P,[row(pair(A,B),pair(C,D),Literal)],false),
    var(A),A==B,var(C),var(D),C\==D,A\==C,Literal=='$VAR'(1),var(X),var(Y),var(Z),var(L),
    sync_diagnostic_stage(first_page(P)),
    remote_toplevel_call_synch(Node,P,member(V,[a,b,c]),First,[template(V),limit(1),timeout(3)]),
    First==success(P,[a],true),
    sync_diagnostic_stage(second_page(P)),
    remote_toplevel_next_synch(Node,P,Second,[timeout(3)]),Second==success(P,[b],true),
    sync_diagnostic_stage(asynchronous_next(P)),
    remote_toplevel_next(Node,P),
    receive({success(P,Rows,false)->Rows==[c]},[timeout(3),on_timeout(fail)]),
    sync_diagnostic_stage(failure_answer(P)),
    remote_toplevel_call_synch(Node,P,fail,F,[timeout(3)]),F==failure(P),
    sync_diagnostic_stage(error_answer(P)),
    remote_toplevel_call_synch(Node,P,throw(probe),E,[timeout(3)]),E==error(P,probe),
    sync_diagnostic_stage(timeout_then_fresh(P)),
    remote_toplevel_call_synch(Node,P,(sleep(0.1),V=old),Early,
        [template(V),timeout(0),on_timeout(Early=waiting)]),Early==waiting,
    remote_toplevel_call_synch(Node,P,V=fresh,Fresh,[template(V),timeout(3)]),Fresh==success(P,[fresh],false),
    sync_diagnostic_stage(failing_timeout_callback(P)),
    \+ remote_toplevel_call_synch(Node,P,sleep(0.05),_,[timeout(0),on_timeout(fail)]),
    sync_diagnostic_stage(throwing_timeout_callback(P)),
    catch(remote_toplevel_call_synch(Node,P,sleep(0.05),_,[timeout(0),on_timeout(throw(callback_probe))]),CE,true),
    CE==callback_probe,
    sync_diagnostic_stage(output_mismatch(P)),
    \+ remote_toplevel_call_synch(Node,P,true,wrong,[timeout(3)]),
    remote_toplevel_call_synch(Node,P,true,After,[template(ok),timeout(3)]),After==success(P,[ok],false),
    sync_diagnostic_stage(unrelated_monitor(P)),
    remote_spawn(Node,receive({finish->true}),Unrelated,[]),remote_monitor(Node,Unrelated,Ref),
    remote_toplevel_call_synch(Node,P,true,_,[timeout(3)]),
    remote_send(Node,Unrelated,finish),
    receive({down(Unrelated,Ref,true)->true},[timeout(3),on_timeout(fail)]),
    self(Parent),
    sync_diagnostic_stage(shared_client(P)),
    spawn(user:shared_sync_client(Node,P,Parent),Child,[link(false)]),
    receive({shared_sync_result(Child,Shared)->Shared==success(P,[shared],false)},[timeout(3),on_timeout(fail)]),
    sync_diagnostic_stage(remote_termination(P)),
    remote_toplevel_spawn(Node,Doomed,[session(true)]),
    remote_monitor(Node,Doomed,ControlRef),
    spawn(user:kill_sync_remote(Node,Doomed),_,[link(false)]),
    catch(remote_toplevel_next_synch(Node,Doomed,_,[timeout(3)]),Down,true),
    Down=toplevel_down(Observed),
    receive({down(Doomed,ControlRef,Actual)->Observed==Actual},[timeout(3),on_timeout(fail)]).

kill_sync_remote(Node,Pid) :- sleep(0.05),remote_exit(Node,Pid,kill).

shared_sync_client(Node,P,Parent) :-
    self(Me),remote_toplevel_call_synch(Node,P,true,Answer,[template(shared),timeout(3)]),
    Parent ! shared_sync_result(Me,Answer).

sync_legacy_test(Port) :-
    format(atom(URL),'ws://127.0.0.1:~w/actor',[Port]),remote_node_open(URL,Node),remote_toplevel_spawn(Node,P,[session(true)]),
    catch(remote_toplevel_call_synch(Node,P,true,_,[timeout(0)]),Error,true),
    Error=error(permission_error(use,toplevel_correlation,URL),_),
    catch(remote_toplevel_next_synch(Node,P,_,[timeout(0)]),NextError,true),
    NextError=error(permission_error(use,toplevel_correlation,URL),_),
    catch(toplevel_actors:toplevel_call_synch(P,true,_,[timeout(0)]),PublicError,true),
    PublicError=error(permission_error(use,toplevel_correlation,URL),_),
    catch(toplevel_actors:toplevel_next_synch(P,_,[timeout(0)]),PublicNextError,true),
    PublicNextError=error(permission_error(use,toplevel_correlation,URL),_),
    remote_toplevel_call(Node,P,true,[]),
    receive({success(P,[swi],false)->true},[timeout(3),on_timeout(fail)]),
    remote_toplevel_halt(Node,P),receive_halted(P),remote_node_close(Node),
    writeln('Unsupported synchronous peer preserves asynchronous access: ok').

canonical_outbound_session(Node,Pid) :-
    remote_toplevel_call(Node,Pid,L='$VAR'(1),
        [template(row(pair(X,X),pair(Y,Z),L,'a b'))]),
    receive({success(Pid,Rows,false) -> true},[timeout(5),on_timeout(fail)]),
    Rows=[row(pair(A,B),pair(C,D),Literal,'a b')],
    var(A), A == B, var(C), var(D), C \== D, A \== C,
    Literal == '$VAR'(1), var(X), var(Y), var(Z), var(L),
    remote_toplevel_call(Node,Pid,member(V,[a,b,c]),[template(pair(V,V)),limit(2)]),
    receive({success(Pid,First,true) -> First == [pair(a,a),pair(b,b)]},[timeout(5),on_timeout(fail)]),
    remote_toplevel_next(Node,Pid),
    receive({success(Pid,Last,false) -> Last == [pair(c,c)]},[timeout(5),on_timeout(fail)]),
    remote_toplevel_call(Node,Pid,throw(error(probe,context(remote,_))),[]),
    receive({error(Pid,Error) -> true},[timeout(5),on_timeout(fail)]),
    Error=error(probe,context(remote,Detail)), var(Detail),
    remote_toplevel_call(Node,Pid,fail,[]),
    receive({failure(Pid) -> true},[timeout(5),on_timeout(fail)]).

legacy_outbound_test(Port) :-
    distribution_url(Port,URL),remote_node_open(URL,Node),
    remote_toplevel_spawn(Node,Pid,[session(true)]),
    remote_toplevel_call(Node,Pid,true,[template(ignored)]),
    receive({success(Pid,[swi],false) -> true},[timeout(5),on_timeout(fail)]),
    remote_toplevel_halt(Node,Pid),receive_halted(Pid),remote_node_close(Node),
    writeln('Trealla legacy outbound answer fixture: ok').

receive_halted(Pid) :-
    receive({
        halted(Pid, true) -> true ;
        down(Pid, _, _) -> user:receive_halted(Pid)
    }, [timeout(2),on_timeout(fail)]).

distribution_actor_test(Port) :-
    format(atom(URL), 'ws://127.0.0.1:~w/ws', [Port]),
    remote_node_open(URL, Node),
    remote_spawn(Node,
                 receive({hello -> output(got)}),
                 Pid, []),
    remote_send(Node, Pid, hello),
    receive({output(Pid, got) -> true}, [timeout(2),on_timeout(fail)]),
    receive({down(Pid, _, true) -> true}, [timeout(2),on_timeout(fail)]),
    remote_node_close(Node),
    format('Trealla distributed actor test: ok~n').

remote_copied_value(remote_copy).

distribution_source_isolation_test(Port) :-
    distribution_url(Port, URL),
    remote_node_open(URL, Node),
    remote_spawn(Node,
                 (remote_text_value(X), output(source_actor(X))),
                 ActorPid,
                 [src_text('remote_text_value(remote_text).')]),
    receive({output(ActorPid, source_actor(remote_text)) -> true},
            [timeout(5),on_timeout(throw(source_actor_output_timeout))]),
    receive({down(ActorPid, _, true) -> true},
            [timeout(5),on_timeout(throw(source_actor_down_timeout))]),
    remote_spawn(Node,
                 (remote_copied_value(X), output(source_copy(X))),
                 CopyPid,
                 [src_predicates([remote_copied_value/1])]),
    receive({output(CopyPid, source_copy(remote_copy)) -> true},
            [timeout(5),on_timeout(throw(source_copy_output_timeout))]),
    receive({down(CopyPid, _, true) -> true},
            [timeout(5),on_timeout(throw(source_copy_down_timeout))]),
    remote_toplevel_spawn(Node, TopPid,
                          [src_list([remote_top_value(remote_top)])]),
    remote_toplevel_call(Node, TopPid, remote_top_value(Y), [template(Y)]),
    receive({success(TopPid, [remote_top], false) -> true ;
             error(TopPid, Error) -> throw(Error) ;
             down(TopPid, _, Reason) -> throw(source_toplevel_down(Reason))},
            [timeout(5),on_timeout(throw(source_toplevel_success_timeout))]),
    receive({down(TopPid, _, true) -> true},
            [timeout(5),on_timeout(throw(source_toplevel_down_timeout))]),
    remote_node_close(Node),
    format('Distributed source isolation test: ok~n').

distribution_actor_return_test(Port) :-
    distribution_url(Port, URL),
    remote_node_open(URL, Node),
    self(Self),
    remote_spawn(Node, receive({ping(From) -> From ! pong}), Pid, []),
    remote_send(Node, Pid, ping(Self)),
    receive({pong -> true}, [timeout(5),on_timeout(fail)]),
    receive({down(Pid, _, true) -> true},
            [timeout(5),on_timeout(fail)]),
    remote_node_close(Node),
    format('Explicit return-message test: ok~n').

distribution_terminal_test(HomePort, RemotePort) :-
    format(atom(HomeURL), 'http://127.0.0.1:~w', [HomePort]),
    spawn(web_prolog:web_prolog_node(HomePort, [node_url(HomeURL)]), _,
          [link(false)]),
    sleep(0.1),
    distribution_url(RemotePort, RemoteURL),
    self(Parent),
    spawn(distributed_terminal_worker(RemoteURL, Parent, remote_terminal), _,
          [target(Parent),link(false)]),
    receive({terminal_output(_Source, remote_terminal) -> true ;
             distributed_terminal_done(remote_terminal) -> fail},
            [timeout(8),on_timeout(fail)]),
    receive({distributed_terminal_done(remote_terminal) -> true},
            [timeout(8),on_timeout(fail)]),
    format('Trealla distributed terminal acknowledgement test: ok~n').

distribution_swi_terminal_test(HomePort, SWIPort) :-
    format(atom(HomeURL), 'http://127.0.0.1:~w', [HomePort]),
    spawn(web_prolog:web_prolog_node(HomePort, [node_url(HomeURL)]), _,
          [link(false)]),
    sleep(0.1),
    format(atom(RemoteURL), 'http://127.0.0.1:~w', [SWIPort]),
    self(Parent),
    spawn(distributed_terminal_worker(RemoteURL, Parent, swi_terminal), _,
          [target(Parent),link(false)]),
    receive({terminal_output(_Source, swi_terminal) -> true ;
             distributed_terminal_done(swi_terminal) -> fail},
            [timeout(8),on_timeout(fail)]),
    receive({distributed_terminal_done(swi_terminal) -> true},
            [timeout(8),on_timeout(fail)]),
    format('Trealla-to-SWI distributed terminal test: ok~n').

distribution_toplevel_terminal_test(HomePort, RemotePort) :-
    format(atom(HomeURL), 'http://127.0.0.1:~w', [HomePort]),
    spawn(web_prolog:web_prolog_node(HomePort, [node_url(HomeURL)]), _,
          [link(false)]),
    sleep(0.1),
    distribution_url(RemotePort, RemoteURL),
    self(Parent),
    spawn(distributed_toplevel_terminal_worker(RemoteURL, Parent), _,
          [target(Parent),link(false)]),
    receive({terminal_output(_Source, toplevel_terminal) -> true ;
             distributed_toplevel_terminal_done -> fail},
            [timeout(8),on_timeout(fail)]),
    receive({distributed_toplevel_terminal_done -> true},
            [timeout(8),on_timeout(fail)]),
    format('Distributed toplevel terminal acknowledgement test: ok~n').

distribution_terminal_input_test(HomePort, RemotePort) :-
    format(atom(HomeURL), 'http://127.0.0.1:~w', [HomePort]),
    spawn(web_prolog:web_prolog_node(HomePort, [node_url(HomeURL)]), _,
          [link(false)]),
    sleep(0.1),
    distribution_url(RemotePort, RemoteURL),
    self(Parent),
    spawn(distributed_terminal_input_worker(RemoteURL, Parent), _,
          [target(Parent),link(false)]),
    receive({prompt(Source, Ref, remote_prompt) -> respond(Source, Ref, hello)},
            [timeout(8),on_timeout(fail)]),
    receive({terminal_output(_Source, answer(hello)) -> true ;
             distributed_terminal_input_done -> fail},
            [timeout(8),on_timeout(fail)]),
    receive({distributed_terminal_input_done -> true},
            [timeout(8),on_timeout(fail)]),
    format('Distributed terminal input roundtrip test: ok~n').

distributed_terminal_worker(RemoteURL, Parent, Tag) :-
    spawn(actors:terminal_output(Tag), Pid,
          [node(RemoteURL),monitor(true),link(false)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(8),on_timeout(fail)]),
    Parent ! distributed_terminal_done(Tag).

distributed_toplevel_terminal_worker(RemoteURL, Parent) :-
    remote_node_open(RemoteURL, Node),
    remote_toplevel_spawn(Node, Pid, [session(false)]),
    remote_toplevel_call(Node, Pid, terminal_output(toplevel_terminal), []),
    receive({success(Pid, _, false) -> true},
            [timeout(8),on_timeout(fail)]),
    remote_node_close(Node),
    Parent ! distributed_toplevel_terminal_done.

distributed_terminal_input_worker(RemoteURL, Parent) :-
    spawn((input(remote_prompt, Answer),
           terminal_output(answer(Answer))), Pid,
          [node(RemoteURL),monitor(true),link(false)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(8),on_timeout(fail)]),
    Parent ! distributed_terminal_input_done.

distribution_service_test(Port) :-
    distribution_url(Port, URL),
    self(Self),
    Service = echo@URL,
    Service ! echo(Self, first),
    receive({echo(first) -> true}, [timeout(5),on_timeout(fail)]),
    format('Published service routing test: ok~n').

distribution_service_reconnect_test(Port) :-
    distribution_url(Port, URL),
    self(Self),
    Service = echo@URL,
    Service ! echo(Self, before_drop),
    receive({echo(before_drop) -> true}, [timeout(5),on_timeout(fail)]),
    remote_drop_connection(URL),
    Service ! echo(Self, after_reconnect),
    receive({echo(after_reconnect) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Published service reconnect test: ok~n').

start_echo_service :-
    spawn(service_echo_loop, Pid, [link(false)]),
    register_service(echo, Pid).

service_echo_loop :-
    receive({
        echo(From, Tag) ->
            From ! echo(Tag),
            service_echo_loop
    }).

distribution_swi_fixture_test(Port) :-
    format(atom(URL), 'ws://127.0.0.1:~w/actor', [Port]),
    remote_node_open(URL, Node),
    remote_toplevel_spawn(Node, Pid, [session(true)]),
    remote_toplevel_call(Node, Pid, true, []),
    receive({success(Pid, [swi], false) -> true},
            [timeout(2),on_timeout(fail)]),
    remote_node_close(Node),
    format('Trealla-to-SWI distribution test: ok~n').

distribution_actor_caller_test(Port) :-
    self(Parent),
    spawn(distributed_actor_caller(Port, Parent), _, [link(false)]),
    receive({distributed_actor_caller_ok -> true},
            [timeout(3),on_timeout(fail)]),
    format('Actor-owned distributed connection test: ok~n').

distribution_spawn_disconnect_test(Port) :-
    websocket_server_start(Port, disconnect_during_spawn, Server),
    sleep(0.05),
    format(atom(URL), 'ws://127.0.0.1:~w/drop', [Port]),
    remote_node_open(URL, Node),
    catch(remote_spawn(Node, true, _, []), Error, true),
    Error = error(remote_connection_closed(URL, _), remote_spawn/4),
    remote_node_close(Node),
    websocket_server_stop(Server),
    format('Disconnect-during-spawn test: ok~n').

transparent_connection_drop_test(Port) :-
    websocket_server_start(Port, spawn_then_disconnect, Server),
    sleep(0.05),
    format(atom(URL), 'ws://127.0.0.1:~w/drop', [Port]),
    spawn(receive({wait -> true}), Pid,
          [node(URL),monitor(true),link(false)]),
    receive({down(Pid, Pid, connection_closed) -> true},
            [timeout(5),on_timeout(fail)]),
    websocket_server_stop(Server),
    format('Transparent connection-drop test: ok~n').

spawn_then_disconnect(WS, '/drop') :-
    accept_transport_hello(WS),
    ws_receive(WS, text(_Spawn)),
    web_prolog:object([type-string_atom(spawned),pid-number(51)], JSON),
    web_prolog:web_prolog_send(WS, JSON).

transparent_actor_test(Port) :-
    distribution_url(Port, URL),
    spawn(receive({hello -> output(got)}), Pid,
          [node(URL),monitor(true)]),
    Pid ! hello,
    receive({output(Pid, got) -> true}, [timeout(5),on_timeout(fail)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent spawn/send test: ok~n').

transparent_send_completion_test(Port) :-
    distribution_url(Port, URL),
    spawn(receive({hello -> true}), Pid,
          [node(URL),monitor(true),link(false)]),
    Pid ! hello,
    receive({down(Pid, Pid, true) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent send/completion test: ok~n').

transparent_return_message_test(Port) :-
    distribution_url(Port, URL),
    self(Self),
    spawn(receive({ping(From) -> From ! pong}), Pid,
          [node(URL),monitor(true),link(false)]),
    Pid ! ping(Self),
    receive({pong -> true}, [timeout(5),on_timeout(fail)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent return-message test: ok~n').

transparent_spawn_return_test(Port) :-
    distribution_url(Port, URL),
    self(Self),
    spawn((Self ! spawned_reply, receive({finish -> true})), Pid,
          [node(URL),monitor(true),link(false)]),
    receive({spawned_reply -> true}, [timeout(5),on_timeout(fail)]),
    Pid ! finish,
    receive({down(Pid, Pid, true) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent spawn return-message test: ok~n').

transparent_actor_return_test(Port) :-
    self(Parent),
    spawn(actor_return_roundtrip(Port, Parent), _, [link(false)]),
    receive({actor_return_ok -> true}, [timeout(8),on_timeout(fail)]),
    format('Actor-owned return-message test: ok~n').

actor_return_roundtrip(Port, Parent) :-
    distribution_url(Port, URL),
    self(Self),
    spawn(receive({ping(From) -> From ! pong}), Pid,
          [node(URL),monitor(true),link(false)]),
    Pid ! ping(Self),
    receive({pong -> true}, [timeout(5),on_timeout(fail)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(5),on_timeout(fail)]),
    Parent ! actor_return_ok.

transparent_http_node_test(Port) :-
    format(atom(NodeURL), 'http://127.0.0.1:~w', [Port]),
    spawn(true, Pid, [node(NodeURL),monitor(true),link(false)]),
    Pid = _@NodeURL,
    receive({down(Pid, Pid, true) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent HTTP node URL test: ok~n').

transparent_monitor_exit_test(Port) :-
    distribution_url(Port, URL),
    spawn(receive({wait -> true}), Pid, [node(URL),link(false)]),
    monitor(Pid, Ref),
    exit(Pid, transparent_exit),
    receive({down(Pid, Ref, transparent_exit) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent monitor/exit test: ok~n').

transparent_demonitor_test(Port) :-
    distribution_url(Port, URL),
    spawn(receive({wait -> true}), Pid, [node(URL),link(false)]),
    monitor(Pid, Ref),
    demonitor(Ref, [flush]),
    exit(Pid, demonitor_test),
    receive({down(Pid, Ref, _) -> fail},
            [timeout(0.2),on_timeout(true)]),
    format('Transparent demonitor test: ok~n').

transparent_link_test(Port) :-
    self(Parent),
    spawn(transparent_link_parent(Port, Parent), LocalParent, [link(false)]),
    receive({linked_remote(Pid) -> true}, [timeout(5),on_timeout(fail)]),
    monitor(Pid, Ref),
    LocalParent ! finish,
    receive({down(Pid, Ref, kill) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent remote-link test: ok~n').

transparent_multi_monitor_test(Port) :-
    distribution_url(Port, URL),
    spawn(receive({wait -> true}), Pid, [node(URL),link(false)]),
    self(Parent),
    spawn(transparent_watcher(Pid, Parent), _, [link(false)]),
    spawn(transparent_watcher(Pid, Parent), _, [link(false)]),
    receive({watching(Pid, Ref1) -> true}, [timeout(5),on_timeout(fail)]),
    receive({watching(Pid, Ref2) -> true}, [timeout(5),on_timeout(fail)]),
    Ref1 \== Ref2,
    exit(Pid, watched_exit),
    receive({watched_down(Pid, Ref1, watched_exit) -> true},
            [timeout(5),on_timeout(fail)]),
    receive({watched_down(Pid, Ref2, watched_exit) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Transparent multiple-monitor test: ok~n').

transparent_spawn_and_explicit_monitor_test(Port) :-
    distribution_url(Port, URL),
    spawn(receive({wait -> true}), Pid,
          [node(URL),monitor(true),link(false)]),
    self(Parent),
    spawn(transparent_watcher(Pid, Parent), _, [link(false)]),
    receive({watching(Pid, Ref) -> true}, [timeout(5),on_timeout(fail)]),
    exit(Pid, combined_monitor_exit),
    receive({down(Pid, Pid, combined_monitor_exit) -> true},
            [timeout(5),on_timeout(fail)]),
    receive({watched_down(Pid, Ref, combined_monitor_exit) -> true},
            [timeout(5),on_timeout(fail)]),
    format('Spawn plus explicit remote-monitor test: ok~n').

transparent_watcher(Pid, Parent) :-
    monitor(Pid, Ref),
    Parent ! watching(Pid, Ref),
    receive({down(Pid, Ref, Reason) -> Parent ! watched_down(Pid, Ref, Reason)},
            [timeout(5),on_timeout(fail)]).

transparent_link_parent(Port, Parent) :-
    distribution_url(Port, URL),
    spawn(receive({never -> true}), Pid, [node(URL)]),
    Parent ! linked_remote(Pid),
    receive({finish -> true}).

distribution_url(Port, URL) :-
    format(atom(URL), 'ws://127.0.0.1:~w/ws', [Port]).

disconnect_during_spawn(WS, '/drop') :-
    accept_transport_hello(WS),
    ws_receive(WS, text(_Spawn)).

accept_transport_hello(WS) :-
    ws_receive(WS, text(_Hello)).

distributed_actor_caller(Port, Parent) :-
    format(atom(URL), 'ws://127.0.0.1:~w/ws', [Port]),
    remote_node_open(URL, Node),
    remote_toplevel_spawn(Node, Pid, [session(true)]),
    remote_toplevel_call(Node, Pid, member(X, [inside_actor]), [template(X)]),
    receive({success(Pid, [inside_actor], false) -> true},
            [timeout(2),on_timeout(fail)]),
    remote_node_close(Node),
    Parent ! distributed_actor_caller_ok.

% Exercise explicit close while a correlated next request is pending. The
% second connection's public monitor must remain usable after teardown.
sync_explicit_close_test(Port) :-
    sync_diagnostic_stage(explicit_close_start(Port)),
    distribution_url(Port,URL),
    remote_node_open(URL,Other),
    remote_spawn(Other,receive({finish -> true}),Unrelated,[link(false)]),
    remote_monitor(Other,Unrelated,Ref),
    forall(between(1,4,_),user:sync_explicit_close_once(URL)),
    remote_send(Other,Unrelated,finish),
    receive({down(Unrelated,Ref,true) -> true},[timeout(3),on_timeout(fail)]),
    remote_node_close(Other),
    format('Explicit concurrent close and unrelated monitor on ~w: ok~n',[Port]).

sync_explicit_close_once(URL) :-
    sync_diagnostic_stage(close_iteration_start(URL)),
    remote_node_open(URL,Node),
    Node=remote_node(_,Reader,Writer),
    remote_toplevel_spawn(Node,P,[session(true)]),
    self(Parent),
    spawn(user:sync_explicit_closer(Node,Parent),Closer,[link(false)]),
    sync_diagnostic_stage(close_pending_next(P)),
    catch(remote_toplevel_next_synch(Node,P,Answer,[timeout(3)]),Error,true),
    sync_diagnostic_stage(close_wait_returned(P,Error)),
    Error==toplevel_down(connection_closed),var(Answer),
    receive({explicit_close_done(Closer,Outcome) -> Outcome==ok},[timeout(3),on_timeout(fail)]),
    sync_diagnostic_stage(close_threads_retired(Reader,Writer)),
    \+ actors:actor_thread(Reader,_),
    \+ actors:actor_thread(Writer,_),
    remote_node_close(Node).

sync_explicit_closer(Node,Parent) :-
    sleep(0.05),self(Me),
    catch((remote_node_close(Node),Outcome=ok),Error,Outcome=error(Error)),
    Parent ! explicit_close_done(Me,Outcome).

% Test-only stage log: keep goal bindings, assertions and deadlines untouched.
sync_diagnostic_stage(Stage) :-
    get_time(Time),thread_self(Thread),
    writeq(sync_stage(Time,Thread,Stage)),nl,flush_output.
