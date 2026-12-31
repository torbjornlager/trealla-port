% One monitored actor, multiple producers. All traffic to the actor uses
% send/2. Coordination uses a separate gate and the parent's native queue.
:- module(busy,[run/6, reader/7, writer/5]).
:- use_module('./actors.pl').
:- op(1000,xfy,if).

run(Mode,Shape,P,Count,Width,Skip) :-
    thread_self(Parent), message_queue_create(Gate),
    findall(z,between(1,Width,_),Payload),
    spawn_runtime(busy:reader(Parent,Gate,Shape,P,Count,Payload,Skip),Pid,
                  [link(false),monitor(true),'$entry_context'(caller)]),
    findall(T,(between(1,P,J),
               thread_create(busy:writer(Parent,Pid,J,Count,Payload),T,[])),Writers),
    length(Writers,P),
    wait_for(Parent,ready),
    ( Mode == live -> thread_send_message(Gate,go) ; true ),
    '$monotonic_time'(Begin),
    forall(member(W,Writers),thread_send_message(W,go)),
    findall(End,(between(1,P,J),wait_for(Parent,sent(J,End))),Times),
    max_list(Times,Last),
    ( Mode == drain -> thread_send_message(Gate,go) ; true ),
    wait_for(Parent,read(Start,Finish)),
    forall(member(W,Writers),thread_join(W,true)),
    receive({down(Pid,Pid,Reason) -> Reason == true},[timeout(15),on_timeout(fail)]),
    message_queue_destroy(Gate),
    Send is (Last-Begin)*1000, Read is (Finish-Start)*1000,
    Total is (max(Last,Finish)-Begin)*1000,
    write(Send),write(' '),write(Read),write(' '),write(Total),nl.

wait_for(T,M) :-
    (thread_get_message(T,M,[timeout(15)]) -> true ; throw(wait_failed(M))).

writer(Parent,Target,J,Count,Payload) :-
    thread_self(T), send(Target,warm(J)), wait_for(T,go),
    forall(between(1,Count,N),send(Target,data(J,N,Payload))),
    '$monotonic_time'(End),
    thread_send_message(Parent,sent(J,End)).

reader(Parent,Gate,Shape,P,Count,Payload,Skip) :-
    self(Me),
    forall(between(1,P,J),receive({warm(J) -> true},[timeout(10),on_timeout(fail)])),
    send(Me,data(0,0,[])), take(Shape,Warm), Warm == data(0,0,[]),
    forall(between(1,Skip,K),(backlog(Shape,K,Term),send(Me,Term))),
    N is Count*P,
    thread_send_message(Parent,ready),wait_for(Gate,go),
    '$monotonic_time'(Start),
    read_all(N,Shape,Messages),
    '$monotonic_time'(Finish),
    thread_send_message(Parent,read(Start,Finish)),
    findall(0,between(1,P,_),Zeros),
    verify(Messages,Payload,Zeros,Final),
    forall(member(V,Final),V==Count),
    forall(between(1,Skip,I),
           (backlog(Shape,I,Expected),receive({X -> X==Expected},[timeout(0),on_timeout(fail)]))),
    receive({Extra -> throw(extra(Extra))},[timeout(0)]).

% For the guard-only workload every message matches data/3. Only the
% predicate distinguishes the backlog from the warm-up and real writers.
backlog(predicate,I,data(-1,I,[])) :- !.
backlog(_,I,keep(I)).

% Record results during the timed loop. All validation runs after the clock.
read_all(0,_,[]) :- !.
read_all(N,Shape,[Message|Tail]) :-
    take(Shape,Message),
    K is N-1, read_all(K,Shape,Tail).

take(any,M) :- receive({M -> true},[timeout(10),on_timeout(fail)]).
take(block,M) :- receive({M -> true}).
take(pattern,data(A,B,C)) :-
    receive({data(A,B,C) -> true},[timeout(10),on_timeout(fail)]).
take(guard,data(A,B,C)) :-
    receive({data(A,B,C) if integer(B) -> true},[timeout(10),on_timeout(fail)]).
take(multi,data(A,B,C)) :-
    receive({stop -> throw(unexpected_stop) ; data(A,B,C) -> true},
            [timeout(10),on_timeout(fail)]).
take(predicate,data(A,B,C)) :-
    receive({data(A,B,C) if A>=0 -> true},[timeout(10),on_timeout(fail)]).

verify([],_,Xs,Xs).
verify([data(J,Seq,Got)|Rest],Payload,Xs,End) :-
    integer(J),integer(Seq),Got == Payload,
    advance(J,Seq,Xs,Next),
    verify(Rest,Payload,Next,End).

advance(1,Seq,[Old|Tail],[Seq|Tail]) :- !, Seq =:= Old+1.
advance(J,Seq,[X|Xs],[X|Ys]) :- J > 1, J1 is J-1, advance(J1,Seq,Xs,Ys).
