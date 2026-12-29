% SPDX-License-Identifier: MIT
:- module(namespace_tests,[namespace_tests/0,namespace_live_test/1]).
:- use_module('./actors.pl').
:- use_module(distribution).
:- use_module(supervisor_actor).

scope_loop(Parent) :-
    receive({
        run(Ref,Goal) ->
            catch((call(Goal) -> Outcome=ok ; Outcome=failed),E,Outcome=error(E)),
            Parent ! scope_result(Ref,Outcome),scope_loop(Parent);
        finish -> true
    }).
new_scope(NS,P) :-
    make_ref(Id),NS=ws_client(Id),self(Parent),
    actors:spawn_scoped(namespace_tests:scope_loop(Parent),P,
        [link(false),monitor(true),'$entry_context'(caller)],NS,internal).
run_scope(P,Goal,Outcome) :-
    make_ref(Ref),P ! run(Ref,Goal),
    receive({scope_result(Ref,Outcome) -> true},[timeout(3),on_timeout(fail)]).
stop_scope(P) :- P ! finish,receive({down(P,P,_) -> true},[timeout(3),on_timeout(fail)]).
new_name(Name) :- make_ref(Id),format(atom(Name),'namespace_name_~w',[Id]).
closed_error(NS,error(error(permission_error(register,closed_namespace,NS),context(actors:register/2,_)))).

namespace_tests :-
    namespace_names_and_survivors,
    namespace_reservations_are_context_local,
    namespace_pid_retirement,
    namespace_remote_alias_withdrawal,
    namespace_reservation_and_publication,
    namespace_inflight_publication,
    forall(between(1,20,_),namespace_registration_race),
    writeln('WebSocket registration namespace teardown: all regressions passed').

namespace_names_and_survivors :-
    new_scope(A,PA),new_scope(B,PB),
    new_name(Owned),new_name(Remote),new_name(Other),new_name(Trusted),
    new_name(Late),new_name(Service),self(Self),
    spawn(receive({finish -> true}),Target,[link(false),monitor(true)]),
    run_scope(PA,register(Owned,Target),ok),
    run_scope(PA,register(Remote,701@'http://namespace-remote.test'),ok),
    run_scope(PB,register(Other,702@'http://namespace-remote.test'),ok),
    register(Trusted,Self),register_service(Service,Target),
    % Lookup, uniqueness and withdrawal belong to the caller's context.
    run_scope(PB,whereis(Owned,undefined),ok),
    run_scope(PB,register(Owned,703@'http://namespace-remote.test'),ok),
    run_scope(PA,whereis(Owned,Target),ok),
    run_scope(PB,unregister(Owned),ok),run_scope(PA,whereis(Owned,Target),ok),
    run_scope(PB,register(Owned,705@'http://namespace-remote.test'),ok),
    retire_registry_namespace(A),retire_registry_namespace(A),
    run_scope(PA,(whereis(Owned,undefined),whereis(Remote,undefined)),ok),
    run_scope(PB,(whereis(Owned,705@'http://namespace-remote.test'),whereis(Other,702@'http://namespace-remote.test')),ok),
    whereis(Trusted,Self),whereis(Owned,undefined),
    whereis_service(Service,Target),
    run_scope(PB,whereis_service(Service,Target),ok),actors:actor_thread(Target,_),actors:actor_thread(PA,_),
    run_scope(PA,register(Late,704@'http://namespace-remote.test'),Rejected),closed_error(A,Rejected),
    run_scope(PA,namespace_tests:try_named_supervisor(Late),RejectedSpawn),closed_error(A,RejectedSpawn),
    % A repeated close cannot erase the identical name owned by another client.
    retire_registry_namespace(A),run_scope(PB,whereis(Owned,705@'http://namespace-remote.test'),ok),
    retire_registry_namespace(B),run_scope(PB,(whereis(Owned,undefined),whereis(Other,undefined)),ok),
    unregister(Trusted),unregister_service(Service),
    Target ! finish,receive({down(Target,Target,true) -> true},[timeout(2),on_timeout(fail)]),
    stop_scope(PA),stop_scope(PB),
    writeln('context-local names, independent teardown, late admission and surviving actors: ok').
try_named_supervisor(Name) :- supervisor_actor:supervisor_spawn([],_,[name(Name),link(false)]).

% Pending names are private too; retiring A must leave B's reservation intact.
namespace_reservations_are_context_local :-
    new_scope(A,PA),new_scope(B,PB),new_name(Name),self(Parent),
    run_scope(PA,(actors:reserve_spawn_name(Name,T),Parent ! held(a,T)),ok),
    receive({held(a,TA) -> true},[timeout(2),on_timeout(fail)]),
    run_scope(PB,(actors:reserve_spawn_name(Name,T),Parent ! held(b,T)),ok),
    receive({held(b,TB) -> true},[timeout(2),on_timeout(fail)]),
    TA\==TB,run_scope(PA,whereis(Name,undefined),ok),run_scope(PB,whereis(Name,undefined),ok),
    retire_registry_namespace(A),
    \+actors:reserved_spawn_name(Name,TA),actors:reserved_spawn_name(Name,TB),
    run_scope(PB,(catch(register(Name,777@'http://namespace-remote.test'),E,true),
         nonvar(E),E=error(permission_error(register,actor_name,Name),_)),ok),
    actors:release_spawn_name(TB),
    run_scope(PB,register(Name,777@'http://namespace-remote.test'),ok),
    retire_registry_namespace(A),run_scope(PB,whereis(Name,777@'http://namespace-remote.test'),ok),
    retire_registry_namespace(B),stop_scope(PA),stop_scope(PB).

% One PID may have an alias in each context; actual death sweeps all its aliases.
namespace_pid_retirement :-
    new_scope(A,PA),new_scope(B,PB),new_name(Name),
    spawn(receive({finish -> true}),Target,[link(false),monitor(true)]),
    run_scope(PA,register(Name,Target),ok),run_scope(PB,register(Name,Target),ok),
    Target ! finish,receive({down(Target,Target,true) -> true},[timeout(2),on_timeout(fail)]),
    run_scope(PA,whereis(Name,undefined),ok),run_scope(PB,whereis(Name,undefined),ok),
    retire_registry_namespace(A),retire_registry_namespace(B),stop_scope(PA),stop_scope(PB).

namespace_remote_alias_withdrawal :-
    new_scope(A,PA),new_scope(B,PB),new_name(Name),
    One=701@'http://namespace-remote.test',Two=702@'http://namespace-remote.test',
    run_scope(PA,register(Name,One),ok),run_scope(PB,register(Name,Two),ok),
    actors:remove_remote_aliases([One]),
    run_scope(PA,whereis(Name,undefined),ok),run_scope(PB,whereis(Name,Two),ok),
    retire_registry_namespace(A),run_scope(PB,whereis(Name,Two),ok),
    retire_registry_namespace(B),stop_scope(PA),stop_scope(PB).

reserve_and_wait(Parent,Name) :-
    actors:reserve_spawn_name(Name,Token),
    Parent ! reserved(Token),receive({publish -> true}),
    catch(namespace_tests:publish_test_actor(Token),Error,true),
    Parent ! publication(Error),actors:release_spawn_name(Token).
publish_test_actor(Token) :- spawn_runtime(true,_,[link(false),'$name_reservation'(Token)]).
namespace_reservation_and_publication :-
    new_scope(NS,P),new_name(Name),self(Parent),make_ref(Ref),
    P ! run(Ref,namespace_tests:reserve_and_wait(Parent,Name)),
    receive({reserved(Token) -> true},[timeout(2),on_timeout(fail)]),
    actors:reserved_spawn_name(Name,Token),retire_registry_namespace(NS),
    \+ actors:reserved_spawn_name(Name,Token),\+ actors:spawn_name_owner(Token,_),
    % Reuse the freed name while the old creator is still alive.
    register(Name,888@'http://namespace-remote.test'),P ! publish,
    receive({publication(Error) -> true},[timeout(3),on_timeout(fail)]),
    Error=error(permission_error(register,closed_namespace,NS),_),
    receive({scope_result(Ref,ok) -> true},[timeout(2),on_timeout(fail)]),
    whereis(Name,888@'http://namespace-remote.test'),unregister(Name),stop_scope(P),
    writeln('pending reservation retired and late startup publication rejected: ok').

wait_preparation(Parent) :-
    self(Me),Parent ! preparing(Me),receive({continue_preparation -> true}).
should_not_run(Parent) :- Parent ! unexpected_goal_execution.
create_preparing(Parent,Name) :-
    with_spawn_name([name(Name)],_,namespace_tests:create_preparing_actor(Parent)).
create_preparing_actor(Parent,NameOptions) :-
    append(NameOptions,[link(false),monitor(true),'$entry_context'(caller),
        src_list([(:- namespace_tests:wait_preparation(Parent))])],Options),
    spawn_runtime(namespace_tests:should_not_run(Parent),_,Options).
namespace_inflight_publication :-
    new_scope(NS,P),new_name(Name),self(Parent),make_ref(Ref),
    P ! run(Ref,namespace_tests:create_preparing(Parent,Name)),
    receive({preparing(Child) -> true},[timeout(3),on_timeout(fail)]),
    monitor(Child,ChildRef),retire_registry_namespace(NS),Child ! continue_preparation,
    receive({scope_result(Ref,Result) -> true},[timeout(3),on_timeout(fail)]),
    closed_error(NS,Result),
    receive({down(Child,ChildRef,_) -> true},[timeout(3),on_timeout(fail)]),
    whereis(Name,undefined),actors:actor_thread(P,_),
    receive({unexpected_goal_execution -> fail},[timeout(0),on_timeout(true)]),
    stop_scope(P),
    writeln('disconnect during child source preparation prevents late publication/goal execution: ok').

namespace_registration_race :-
    new_scope(NS,P),new_name(Name),make_ref(Ref),
    P ! run(Ref,register(Name,999@'http://namespace-remote.test')),
    retire_registry_namespace(NS),
    receive({scope_result(Ref,Result) -> true},[timeout(2),on_timeout(fail)]),
    ( Result==ok -> true ; closed_error(NS,Result) ),
    whereis(Name,undefined),stop_scope(P).

namespace_live_test(Port) :-
    format(atom(URL),'http://localhost:~w',[Port]),
    remote_node_open(URL,A),remote_node_open(URL,B),
    setup_call_cleanup(true,namespace_tests:live_namespace_sessions(A,B),
        (remote_node_close(A),remote_node_close(B))),
    format('Live WebSocket namespace teardown on ~w: ok~n',[Port]).
live_namespace_sessions(A,B) :-
    remote_toplevel_spawn(A,TA,[session(true)]),remote_toplevel_spawn(B,TB,[session(true)]),
    new_name(Name),new_name(Other),
    remote_toplevel_call_synch(A,TA,register(Name,901@'http://namespace-remote.test'),_,[timeout(3)]),
    remote_toplevel_call_synch(B,TB,(whereis(Name,undefined),register(Other,902@'http://namespace-remote.test')),Before,[timeout(3)]),
    Before=success(_,_,_),remote_node_close(A),
    wait_alias_gone(B,TB,Name,50),
    remote_toplevel_call_synch(B,TB,whereis(Other,902@'http://namespace-remote.test'),After,[timeout(3)]),
    After=success(_,_,_),remote_toplevel_halt(B,TB).
wait_alias_gone(B,Top,Name,Tries) :-
    remote_toplevel_call_synch(B,Top,whereis(Name,undefined),Answer,[timeout(3)]),
    (Answer=success(_,_,_) -> true
    ; Tries>0,sleep(0.02),Next is Tries-1,wait_alias_gone(B,Top,Name,Next)).
