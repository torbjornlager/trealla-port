% One reader holds its module open, a second thread closes other modules.
% No name is shared between the two threads.
lookup_run(Order, Rounds, Depth, Reads) :-
    thread_self(Parent),
    thread_create(writer(Parent,Rounds,Depth), W, []),
    forall(between(1,Rounds,I),test_round(Order,I,W,Reads)),
    thread_join(W,true),
    writeln(done(Order,Rounds,Depth,Reads)).

writer(Parent,N,Depth) :-
    forall(between(1,N,I),
      ( thread_get_message(start(I)),
        stack(Depth,Parent,I),
        thread_send_message(Parent,closed(I)),
        thread_get_message(finished(I)) )).

stack(0,Parent,I) :- !,
    thread_send_message(Parent,ready(I)), thread_get_message(close(I)).
stack(Depth,Parent,I) :-
    D is Depth-1, format(atom(Name),'sibling_~d',[D]),
    in_temporary_module(Name,true,user:stack(D,Parent,I)).

test_round(Order,I,W,Reads) :-
    ( Order == after -> true ; start_writer(W,I) ),
    in_temporary_module(held,user:install(held,I),user:check_held(held,Order,I,W,Reads)),
    thread_send_message(W,finished(I)).

install(M,I) :- assertz(M:round_id(I)).
start_writer(W,I) :-
    thread_send_message(W,start(I)), thread_get_message(ready(I)).
read_id(M,I) :- M:round_id(I).
check_held(M,Order,I,W,Reads) :-
    ( Order == after -> start_writer(W,I) ; true ),
    read_id(M,I),
    ( Order == serial ->
        thread_send_message(W,close(I)),thread_get_message(closed(I))
    ; thread_send_message(W,close(I)) ),
    forall(between(1,Reads,J),
        catch(read_id(M,I),error(existence_error(module,M),(:)/2),
              (read_id(M,I),writeln(recovered(I,J,M))))),
    ( Order == serial -> true ; thread_get_message(closed(I)) ),
    read_id(M,I).
