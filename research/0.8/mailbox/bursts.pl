:- module(bursts,[run/4, cold/3, accept/1]).
:- use_module('./actors.pl').
:- op(1000,xfy,if).

% Include registration, sending, selection, draining and validation.
cold(Shape,Skip,N) :-
    '$monotonic_time'(A),
    self(Me), burst(Me,Shape,Skip,N,_,_),
    '$monotonic_time'(B),
    Ms is (B-A)*1000, write(Ms),nl.

run(Shape,Skip,N,Reps) :-
    self(Me),
    burst(Me,Shape,Skip,N,_,_),
    findall(A-B,(between(1,Reps,_),burst(Me,Shape,Skip,N,A,B)),Pairs),
    length(Pairs,Reps),
    times(Pairs,0,0,S,D),
    X is S*1000000/Reps,Y is D*1000000/Reps,
    write(X),write(' '),write(Y),nl.

times([],A,B,A,B).
times([X-Y|Rest],A,B,S,D) :- C is A+X,E is B+Y,times(Rest,C,E,S,D).

burst(Me,Shape,Skip,N,Select,Drain) :-
    forall(between(1,Skip,K),send(Me,item(other,K))),
    forall(between(1,N,I),send(Me,item(wanted,I))),
    nb_setval(checks,0),
    '$monotonic_time'(Begin),
    forall(between(1,N,I),take(Shape,I)),
    '$monotonic_time'(Selected),
    forall(between(1,Skip,K),
           receive({M -> M==item(other,K)},[timeout(0),on_timeout(fail)])),
    '$monotonic_time'(End),
    ( Shape==predicate -> Expected is (Skip+1)*N, nb_getval(checks,Expected) ; true ),
    receive({Extra -> throw(extra(Extra))},[timeout(0)]),
    Select is Selected-Begin, Drain is End-Selected.

take(key,I) :-
    receive({item(wanted,J) -> J==I},[timeout(0),on_timeout(fail)]).
take(predicate,I) :-
    receive({item(Key,J) if bursts:accept(Key) -> J==I},[timeout(0),on_timeout(fail)]).
take(cheap,I) :-
    receive({item(Key,J) if Key==wanted -> J==I},[timeout(0),on_timeout(fail)]).

accept(Key) :-
    nb_getval(checks,N),Next is N+1,nb_setval(checks,Next),Key==wanted.
