% One sample per process. Native control messages use separate channels.
% All timed traffic goes through Web Prolog send/2 and receive/2.
:- module(contention,[run/5,reader/6,writer/5]).
:- use_module('./actors.pl').

run(Layout, Mode, P, Count, Width) :-
    ( Layout == shared -> R = 1 ; R = P ),
    thread_self(Parent),
    findall(z,between(1,Width,_),Payload),
    findall(box(T,Gate,Pid),
        (between(1,R,I),message_queue_create(Gate),
         thread_create(contention:reader(Parent,Gate,Layout,I,Count,Payload),T,[]),
         wait(Parent,box(I,Pid))), Boxes),
    findall(W,
        (between(1,P,J),destination(Layout,J,Boxes,Target),
         thread_create(contention:writer(Parent,Target,J,Count,Payload),W,[])), Writers),
    forall(between(1,P,I),wait(Parent,ready(I))),
    forall(member(box(_,Gate,_),Boxes),thread_send_message(Gate,prepare(P))),
    forall(between(1,R,I),wait(Parent,prepared(I))),
    ( Mode == live -> release(Boxes) ; true ),
    '$monotonic_time'(Begin),
    forall(member(W,Writers),thread_send_message(W,go)),
    findall(End,(between(1,P,J),wait(Parent,sent(J,End))),Times),
    max_list(Times,Last),
    ( Mode == queued -> release(Boxes) ; true ),
    findall(F,(between(1,R,I),wait(Parent,read(I,F))),ReadTimes),
    max_list([Last|ReadTimes],Finish),
    forall(member(W,Writers),thread_join(W,true)),
    forall(member(box(T,Gate,_),Boxes),(thread_join(T,true),message_queue_destroy(Gate))),
    Burst is (Last-Begin)*1000, Total is (Finish-Begin)*1000,
    write(Burst),write(' '),write(Total),nl.

release(Boxes) :- forall(member(box(_,Gate,_),Boxes),thread_send_message(Gate,go)).
destination(shared,_,[box(_,_,Pid)],Pid).
destination(separate,I,Boxes,Pid) :- nth1(I,Boxes,box(_,_,Pid)).
wait(T,M) :-
    (thread_get_message(T,M,[timeout(15)]) -> true ; throw(wait_failed(M))).

writer(Parent,Target,J,Count,Payload) :-
    thread_self(T),
    send(Target,warm(J)),
    thread_send_message(Parent,ready(J)),
    wait(T,go),
    forall(between(1,Count,N),send(Target,data(J,N,Payload))),
    '$monotonic_time'(End),
    thread_send_message(Parent,sent(J,End)).

reader(Parent,Gate,Layout,I,Count,Payload) :-
    self(Pid), thread_send_message(Parent,box(I,Pid)),
    wait(Gate,prepare(P)),
    ( Layout == shared -> K = P ; K = 1 ),
    forall(between(1,K,_),receive({warm(_) -> true},[timeout(5),on_timeout(fail)])),
    findall(0,between(1,P,_),Init),
    thread_send_message(Parent,prepared(I)), wait(Gate,go),
    N is Count*K,
    drain(N,Layout,I,Payload,Init,Final),
    '$monotonic_time'(End),
    ( Layout == shared -> forall(member(V,Final),V==Count) ; nth1(I,Final,Count) ),
    receive({X -> throw(extra(X))},[timeout(0)]),
    thread_send_message(Parent,read(I,End)).

% Always take the head, so a reordering or a misrouted packet cannot be
% concealed by selective receive. Check every payload and sender ordinal.
drain(0,_,_,_,Xs,Xs) :- !.
drain(N,Layout,I,Payload,Xs,End) :-
    receive({M -> true},[timeout(10),on_timeout(throw(short_read(N)))]),
    M = data(J,Seq,Got), Got == Payload,
    (Layout == shared -> true ; I == J),
    advance(J,Seq,Xs,Next),
    N1 is N-1,
    drain(N1,Layout,I,Payload,Next,End).

advance(1,Seq,[Old|Tail],[Seq|Tail]) :- !, Seq =:= Old+1.
advance(J,Seq,[X|Xs],[X|Ys]) :- J > 1, J1 is J-1, advance(J1,Seq,Xs,Ys).
