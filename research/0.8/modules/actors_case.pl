% Local, isolated fixture. Use the same entry point as the wire relay.
:- use_module('./distribution.pl',[]).
:- use_module('./actors.pl').

actor(Goal, Source, Pid) :-
    actors:spawn_runtime(web_prolog:run_spawn_goal(Goal),Pid,
        ['$entry_context'(caller),'$private_slot',link(false),monitor(true),src_list(Source)]).

one_pair(I, Reads, Mode) :-
    self(Me),
    actor(receive({finish->true}),[sibling(I)],Older),
    isolation:actor_module(Older,First),
    actor(work,[slot_token(I),(work :- receive({start(Args)->user:exercise(Args)}))],Later),
    isolation:actor_module(Later,Second),
    First \== Second,
    send(Later,start(args(Me,Older,Later,Second,I,Reads,Mode))),
    receive({down(Older,Older,true)->true},[timeout(4),on_timeout(throw(older_timeout(I)))]),
    receive({down(Later,Later,Reason)->true},[timeout(4),on_timeout(throw(later_timeout(I)))]),
    ( Reason == true -> true ; throw(later_exit(I,Reason)) ).

exercise(args(Parent,Older,Later,M,I,Reads,Mode)) :-
    self(Later), isolation:actor_module(Later,M),
    M:slot_token(I),
    send(Older,finish),
    forall(between(1,Reads,J),
        catch(M:slot_token(I),E,user:observed(E,Later,M,I,J,Mode))),
    M:slot_token(I),
    isolation:actor_module(Later,M),
    \+ isolation:idle_actor_module(M),
    send(Parent,finished(I)).

observed(error(existence_error(module,M),(:)/2),Later,M,I,J,check) :-
    M:slot_token(I),
    isolation:actor_module(Later,M),
    \+ isolation:idle_actor_module(M),
    writeln(recovered(I,J,Later,M)).
observed(E,_,_,_,_,_) :- throw(E).

pairs(N,Reads) :-
    forall(between(1,N,I),
      (one_pair(I,Reads,check), receive({finished(I)->true},[timeout(2),on_timeout(fail)]))),
    findall(M,isolation:idle_actor_module(M),Free),
    writeln(done(N,Reads,Free)).
