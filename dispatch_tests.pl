% SPDX-License-Identifier: MIT
:- module(dispatch_tests,[run/1,ordered/0]).
:- use_module('./actors.pl').
:- use_module(isolation, []).
:- use_module(sandbox_policy).
:- use_module(body_tests, []).

program(repeated,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({both(X,X) -> go(K,X,R)}).').
program(wide,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({data(label,box(X),[X,42]) -> go(K,X,R)}).').
program(mixed,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X,Y) -> go(K,X,R)}).').
program(counter,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), receive({tick(X) -> go(K,X,R)}).').
program(either,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), (K is N-1;true), receive({tick(X) -> go(K,X,R)}).').
program(nonzero,'go(5,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N+1, receive({tick(X) -> go(K,X,R)}).').
program(throwing,'go(0,_,_) :- throw(done). go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) -> go(K,X,R)}).').

install(Me,Kind,M) :-
    (program(Kind,Text) -> body_tests:prepare(Me,whitelist,Text,M)
    ; body_tests:install(Me,Kind,M)).
inspect(Version,Kind,M) :-
    call(M:clause('$actor_unpack'(_),Body)),term_to_atom(Body,Text),
    (Version==new, \+memberchk(Kind,[mixed,counter,either]) ->
      sub_atom(Text,_,_,_,'payload_read')
    ; \+sub_atom(Text,_,_,_,'payload_read')),
    isolation:load_options_text(M,[src_predicates([go/3])],Copy),
    \+sub_atom(Copy,_,_,_,'payload_read'), \+sub_atom(Copy,_,_,_,'$payload_depth').

run(Version) :-
    self(Me),
    forall(member(Kind,[plain,outer,repeated,wide,nonzero,throwing,mixed,counter,either]),
      setup_call_cleanup(install(Me,Kind,M),
        (inspect(Version,Kind,M),exercise(Kind,Me,M),empty,writeln(Kind)),isolation:cleanup_actor(Me))),
    forall((member(Mode,[whitelist,blacklist]),
            member(G,[actors:payload_read(p(X),X),actors:payload_slice(_,p(Y),Y,_),sandbox_policy:'$payload_depth'])),
           body_tests:denied(sandbox_check_goal(Mode,actor,actor_context,G))),
    writeln(passed_dispatch).

take(M,N,R) :- isolation:run_actor_query(M,go(N,pair(0,0),R)).
queue(Me,Rows) :- forall(member(X,Rows),send(Me,X)).
next(Expected) :- receive({X -> X==Expected},[timeout(0),on_timeout(fail)]).
empty :- receive({_ -> fail},[timeout(0)]).
deep(0,M) :- !, take(M,3,done).
deep(D,M) :- K is D-1, findall(ok,deep(K,M),[ok]).

exercise(plain,Me,M) :-
    queue(Me,[tick(pair(1,1)),tick(pair(2,3)),tick(end)]),
    \+take(M,3,_),next(tick(end)),
    queue(Me,[tick(pair(1,1)),tick(atom),tick(next)]), \+take(M,3,_),next(tick(next)),
    queue(Me,[tick(pair(1,1)),tick(pair(2,X)),tick(done)]), take(M,3,done),var(X),
    queue(Me,[tick(pair(1,1)),tick(pair(Y,Y))]), take(M,2,pair(J,K)),var(J),J==K,Y\==J,
    queue(Me,[tick(pair(1,1)),tick(pair(_,_))]),take(M,2,pair(A,B)),var(A),var(B),A\==B,
    queue(Me,[tick(pair(1,1)),older,tick(pair(2,2)),tick(last)]),take(M,3,last),next(older),
    queue(Me,[keep,tick(pair(1,1)),tick(pair(2,2)),tick(last)]),
    receive({absent -> fail},[timeout(0)]),take(M,3,last),next(keep),
    queue(Me,[tick(pair(1,1)),tick(pair(2,2)),tick(done)]),deep(255,M).
exercise(outer,Me,M) :-
    queue(Me,[tick(packet(pair(1,1))),tick(packet(pair(2,2))),tick(done)]),
    isolation:run_actor_query(M,go(3,packet(pair(0,0)),done)).
exercise(repeated,Me,M) :-
    queue(Me,[both(pair(1,1),pair(1,1)),both(pair(2,2),pair(3,3)),both(pair(4,4),pair(4,4)),both(end,end)]),
    take(M,3,end),next(both(pair(2,2),pair(3,3))).
exercise(wide,Me,M) :-
    queue(Me,[data(label,box(pair(1,1)),[pair(1,1),42]),data(label,box(b),[c,42]),data(label,box(a),[a,42])]),
    take(M,2,a),next(data(label,box(b),[c,42])).
exercise(nonzero,Me,M) :-
    queue(Me,[tick(pair(1,1)),tick(final)]),take(M,3,final).
exercise(throwing,Me,M) :-
    queue(Me,[tick(pair(1,1)),tick(end),tail]),catch(take(M,2,_),E,true),E==done,next(tail).
exercise(mixed,Me,M) :-
    queue(Me,[tick(pair(1,1),first),tick(done,second)]),take(M,2,done).
exercise(counter,Me,M) :- send(Me,tick(done)),take(M,2,done).
exercise(either,Me,M) :-
    queue(Me,[tick(pair(1,1)),tick(done)]),once(take(M,2,done)).

% Start each comparison in the worker. Validate all bindings and the
% complete remaining queue, including earlier structurally rejected terms.
ordered :-
    self(Me),setup_call_cleanup(install(Me,plain,M),traces(Me,M),isolation:cleanup_actor(Me)).
traces(Me,M) :-
    Rows=[tick(pair(1,1)),tick(pair(1,2)),tick(atom),tick(pair(4,_)),tick(pair(X,X)),tick(pair(_,_)),tick(_),other],
    forall((member(A,Rows),member(B,Rows),member(C,Rows),member(D,Rows)),
      (queue(Me,[tick(pair(0,0)),A,B,C,D,tick(pair(9,9)),tick(last)]),
       (take(M,3,V) -> Result=got(V) ; Result=failed),
       drain(Left), T=trace(Result,Left), numbervars(T,0,_), writeq(T),nl)).
drain(Items) :- receive({X -> Items=[X|Xs],drain(Xs)},[timeout(0),on_timeout(Items=[])]).
