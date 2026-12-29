% SPDX-License-Identifier: MIT
:- module(saved_tests,[run/1,ordered/0,seen/1,steal/0]).
:- use_module('./actors.pl').
:- use_module(library(freeze)).
:- op(1000,xfy,if).

save(Rows) :-
    self(Me),forall(member(M,Rows),send(Me,M)),
    receive({absent -> fail},[timeout(0)]).
drain(Rows) :-
    receive({X -> Rows=[X|Xs],drain(Xs)},[timeout(0),on_timeout(Rows=[])]).
expect(M) :- receive({X -> X==M},[timeout(0),on_timeout(fail)]).
empty :- receive({_ -> fail},[timeout(0)]).
miss(K) :- receive({k(K,_) -> fail},[timeout(0)]).
seen(X) :- nb_getval(visits,L),nb_setval(visits,[X|L]),fail.
proof(P) :- nb_getval('$actor_deferred',ready(_,absent(P))).

run(V) :-
    each_key(V), exact, gap, guards, catchall, invalidation, nested, empty,
    writeln(passed_saved).

% A wildcard proof excludes every key but only for its own functor/arity.
each_key(V) :-
    save([k(a),other(a,b)]),
    receive({k(_,_) -> fail},[timeout(0)]), proof(shape(k,2,any)),
    miss(a),
    (V==new -> proof(shape(k,2,any)) ; proof(shape(k,2,exact(a)))),
    miss(1),miss(-17),miss(box(X)),var(X),
    receive({k(A,B) if throw('$abort_goal') -> fail},[timeout(0)]),var(A),var(B),
    receive({other(a,Y) -> Y==b},[timeout(0),on_timeout(fail)]),
    receive({k(Z) -> Z==a},[timeout(0),on_timeout(fail)]),empty.

exact :-
    save([k(a,first),k(2,second),k(3,third)]),
    miss(b),proof(shape(k,2,exact(b))),miss(b),
    freeze(K,Woke=yes),
    receive({k(K,V) -> K==a,V==first},[timeout(0),on_timeout(fail)]),Woke==yes,
    miss(9),proof(shape(k,2,exact(9))),
    receive({k(X,T) -> X==2,T==second},[timeout(0),on_timeout(fail)]),
    expect(k(3,third)),empty.

gap :-
    save([k(-5,neg),k(5,pos),k(key,atom)]),
    miss(1),miss(2),proof(gap(k,2,-4,4)),miss(-4),miss(4),
    miss(0.0),miss(1),miss(2),
    receive({k(5,W) -> W==pos},[timeout(0),on_timeout(fail)]),
    miss(7),miss(8),receive({k(key,Z) -> Z==atom},[timeout(0),on_timeout(fail)]),
    expect(k(-5,neg)),empty.

guards :-
    save([k(a,1),k(a,2),k(b,3)]),miss(c),
    nb_setval(visits,[]),
    forall(between(1,2,_),receive({k(a,I) if saved_tests:seen(I) -> fail},[timeout(0)])),
    nb_getval(visits,[2,1,2,1]),
    miss(c),receive({k(a,_) if throw(error(rejected,ctx)) -> fail ; k(b,V) -> V==3},
                    [timeout(0),on_timeout(fail)]),
    catch(receive({k(a,_) if throw('$abort_goal') -> fail},[timeout(0),on_timeout(fail)]),E,true),
    E=='$abort_goal',expect(k(a,1)),expect(k(a,2)),empty.

catchall :-
    save([old(a),old(b)]),miss(_),
    receive({X -> X==old(a)},[timeout(0),on_timeout(fail)]),
    receive({Y -> Y==old(b)},[timeout(0),on_timeout(fail)]),
    save([x(1),x(2)]),miss(a),
    findall(Z,receive({M -> M==x(1),(Z=a;Z=b)},[timeout(0),on_timeout(fail)]),[a,b]),
    expect(x(2)),empty.

invalidation :-
    save([other(1),other(2)]),miss(_),miss(a),
    save([k(a,later)]),
    receive({k(a,W) -> W==later},[timeout(0),on_timeout(fail)]),
    miss(_),self(Me),send(Me,k(b,live)),actors:'$receive_pattern'(k(b,R)),R==live,
    expect(other(1)),expect(other(2)),empty.

steal :- receive({k(a,1) -> true},[timeout(0),on_timeout(fail)]).
nested :-
    save([k(a,1),k(a,2),tail(x)]),miss(other),
    receive({k(a,1) if saved_tests:steal -> fail ; k(a,I) -> I==2},[timeout(0),on_timeout(fail)]),
    expect(tail(x)),empty.

% Mix functor misses, exact keys, changing integer keys, open values and a
% repeated guard. The trace includes every callback and the residual FIFO.
ordered :-
    Rows=[k(a,atom),k(1,one),k(3,three),k(5,five),k(X,X),other(v),k(2),k(2.0,float)],
    forall((member(A,Rows),member(B,Rows),member(C,Rows),member(D,Rows)),
      ( save([A,B,C,D]), nb_setval(visits,[]),
        receive({missing(_,_) -> fail},[timeout(0)]),
        receive({missing(a,_) -> fail},[timeout(0)]),
        miss(9),miss(7),miss(6),miss(6),
        findall(Result,(member(Key,[2,1,4,3,a]),
            receive({k(Key,V) if saved_tests:seen(Key-V) -> fail},[timeout(0)]),
            receive({k(Key,Z) -> Result=got(Key,Z)},[timeout(0),on_timeout(Result=none(Key))])),Results),
        receive({k(U,W) -> Last=got(U,W)},[timeout(0),on_timeout(Last=none)]),
        nb_getval(visits,Calls),drain(Left),
        Trace=t(Results,Last,Calls,Left),numbervars(Trace,0,_),writeq(Trace),nl )).
