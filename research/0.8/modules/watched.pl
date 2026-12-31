% Observe the actual monitor reason without catching the actor's lookup error.
:- include('./lookup.pl').
:- include('./actors_case.pl').

outcomes(N,Depth,Reads) :-
    % Keep slot 0 occupied so that slot 1 is the one doing the reads.
    actor(receive({finish->true}),[anchor(ok)],Anchor),
    isolation:actor_module(Anchor,AnchorModule),
    thread_self(Parent),
    thread_create(watched(Parent,N,Depth),W,[]),
    forall(between(1,N,I),
      ( (0 is I mod 100 -> writeln(at(I)) ; true),
        thread_send_message(W,start(I)),
        (thread_get_message(Parent,ready(I),[timeout(4)]) -> true ; (thread_property(W,status(Status)) -> writeln(writer_status(Status)) ; writeln(gone(W))), throw(no_ready(I))),
        actor(work,[slot_token(I),(work :- receive({start(Args)->user:read_uncaught(Args)}))],P),
        isolation:actor_module(P,M),
        AnchorModule \== M,
        send(P,start(args(W,P,M,I,Reads))),
        ( thread_get_message(Parent,closed(I),[timeout(4)]) -> true
        ; receive({down(P,P,Why)->writeln(early_down(I,Why))},[timeout(1),on_timeout(writeln(no_early_down(I)))]),
          throw(no_close(I)) ),
        receive({down(P,P,Reason)->true},[timeout(4),on_timeout(throw(no_down(I)))]),
        ( Reason == true -> true
        ; writeln(observed(I,M,down(P,P,Reason))),
          Reason == exception(error(existence_error(module,M),(:)/2)) ),
        \+ isolation:actor_module(P,M), \+ current_module(M),
        findall(S,isolation:idle_actor_module(S),[M]),
        thread_send_message(W,finished(I)) )),
    thread_join(W,true),
    isolation:actor_module(Anchor,AnchorModule),
    send(Anchor,finish),
    receive({down(Anchor,Anchor,true)->true},[timeout(4),on_timeout(fail)]),
    writeln(done(outcomes,N,Depth,Reads)).

read_uncaught(args(W,P,M,I,Reads)) :-
    self(P), isolation:actor_module(P,M), M:slot_token(I),
    thread_send_message(W,close(I)),
    forall(between(1,Reads,_),M:slot_token(I)).

watched(P,N,D) :-
    catch((writer(P,N,D) -> writeln(writer_done) ; writeln(writer_failed),fail),
          E,(writeln(writer_threw(E)),throw(E))).
