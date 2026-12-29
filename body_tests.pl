% SPDX-License-Identifier: MIT
:- module(body_tests,[run/1,ordered/0,install/3]).
:- use_module('./actors.pl').
:- use_module(isolation, []).
:- use_module(sandbox_policy).
:- use_module(library(freeze)).

program(plain,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) -> go(K,X,R)}).').
program(outer,'go(0,V,V) :- !. go(N,packet(S),R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) -> true}), go(K,X,R).').
program(choices,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), (K is N-1;K=0), receive({tick(X) -> go(K,X,R)}).').
program(thrown,'go(0,V,_) :- throw(ball(V)). go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) -> go(K,X,R)}).').
program(change,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, asserta(go(1,_,new)), receive({tick(X) -> go(K,X,R)}).').
program(shared,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), nonvar(S), K is N-1, receive({tick(X) -> go(K,X,R)}).').
program(alias,'go(0,V,V) :- !. go(N,S,A) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) -> go(K,X,A)}).').
program(other,'go(first,V,V). go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) -> go(K,X,R)}).').
program(third,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) -> go(K,X,R)}). go(_,_,extra).').
program(guard,'go(0,V,V) :- !. go(N,S,R) :- S=pair(A,A), integer(A), K is N-1, receive({tick(X) if nonvar(X) -> go(K,X,R)}).').

install(Me,Kind,M) :- program(Kind,Text), prepare(Me,whitelist,Text,M).
prepare(Me,Mode,Text,M) :-
    sandbox_prepare_options(Mode,actor,actor_context,[src_text(Text)],Options),
    isolation:prepare_actor(Me,user,Options,M).

private(M) :- call(M:'$actor_source_pi'('$actor_unpack'/1)).
enabled(Build,M) :- (Build==new -> private(M) ; \+ private(M)).
take(M,N,R) :- isolation:run_actor_query(M,go(N,pair(0,0),R)).
next(Expected) :- receive({X -> X==Expected},[timeout(0),on_timeout(fail)]).
empty :- receive({_ -> fail},[timeout(0)]).
queue(Me,Rows) :- forall(member(X,Rows),send(Me,X)).
denied(Goal) :- catch(Goal,E,true),nonvar(E),E=error(permission_error(_,_,_),_).

run(Build) :-
    self(Me),
    (Build == new ->
       forall(member(Mode,[whitelist,blacklist]),
         denied(sandbox_check_goal(Mode,actor,actor_context,'$actor_unpack'(go(1,V,V)))))
    ; true),
    forall(member(Kind,[plain,outer,choices,thrown,change,shared,alias,other,third,guard]),
      setup_call_cleanup(install(Me,Kind,M),
        ((memberchk(Kind,[plain,outer,choices,thrown,change]) -> enabled(Build,M) ; \+private(M)),
         exercise(Kind,Me,M),empty,writeln(Kind)),isolation:cleanup_actor(Me))),
    program(plain,Text),
    setup_call_cleanup(prepare(Me,blacklist,Text,B),\+ private(B),isolation:cleanup_actor(Me)),
    setup_call_cleanup(install(Me,plain,U),reflect(Me,U,Copy),isolation:cleanup_actor(Me)),
    setup_call_cleanup(prepare(Me,whitelist,Copy,V),
       (enabled(Build,V),exercise(plain,Me,V),empty),isolation:cleanup_actor(Me)),
    forall(member(Operation,[assert,asserta,assertz,assert_ref,asserta_ref,assertz_ref,retract,retractall,abolish,abolish2]),
      setup_call_cleanup(install(Me,plain,T),
       (modify(Operation,T),verify_change(Operation,Me,T),empty),isolation:cleanup_actor(Me))),
    writeln(passed_body).

exercise(plain,Me,M) :-
    queue(Me,[tick(pair(1,2)),tick(pair(1,1))]), \+ take(M,2,_),next(tick(pair(1,1))),
    queue(Me,[tick(atom),tick(next)]), \+take(M,2,_), next(tick(next)),
    queue(Me,[tick(pair(2,X)),tick(base)]), take(M,2,base),var(X),
    queue(Me,[tick(pair(3,3)),tick(pair(Y,Y))]), take(M,2,pair(J,K)),var(J),J==K,Y\==J,
    queue(Me,[older,tick(pair(4,4)),tick(last)]),
    receive({absent -> fail},[timeout(0)]),take(M,2,last),next(older).
exercise(outer,Me,M) :-
    freeze(S,(S=packet(T),var(T),T=pair(0,0),Flag=before)),queue(Me,[tick(packet(pair(1,1))),tick(end)]),
    isolation:run_actor_query(M,go(2,S,end)),Flag==before,S=packet(pair(A,A)),integer(A).
exercise(choices,Me,M) :-
    queue(Me,[tick(pair(1,1)),tick(two),tick(three),tick(four)]),
    findall(R,take(M,2,R),[two,three,four]).
exercise(thrown,Me,M) :-
    queue(Me,[tick(pair(1,1)),tick(result)]),catch(take(M,2,_),E,true),E==ball(result).
exercise(change,Me,M) :- queue(Me,[tick(atom),tail]),take(M,2,new),next(tail).
exercise(Kind,_,_) :- memberchk(Kind,[shared,alias,other,third,guard]).

reflect(Me,M,Copy) :-
    isolation:actor_application_predicates(Me,[go/3]),
    sandbox_policy:sandbox_clause(whitelist,actor,M,[],go(N,S,R),Body),
    var(N),var(S), Body=(S=pair(A,A),integer(A),K is N-1,receive({tick(X) -> go(K,X,R)})),
    denied(sandbox_policy:sandbox_clause(whitelist,actor,M,[],'$actor_unpack'(_),_)),
    catch(isolation:load_options_text(M,[src_predicates(['$actor_unpack'/1])],_),E,true),
    nonvar(E), E=error(existence_error(procedure,_),_),
    isolation:load_options_text(M,[src_predicates([go/3])],Copy),
    \+ sub_atom(Copy,_,_,_,'$actor_unpack'), \+ sub_atom(Copy,_,_,_,'$ordinary_call').

modify(assert,M) :- sandbox_policy:sandbox_assert(whitelist,actor,M,[],go(1,_,new)).
modify(asserta,M) :- sandbox_policy:sandbox_asserta(whitelist,actor,M,[],go(1,_,new)).
modify(assertz,M) :- sandbox_policy:sandbox_assertz(whitelist,actor,M,[],go(1,_,new)).
modify(assert_ref,M) :- sandbox_policy:sandbox_assert(whitelist,actor,M,[],go(1,_,new),_).
modify(asserta_ref,M) :- sandbox_policy:sandbox_asserta(whitelist,actor,M,[],go(1,_,new),_).
modify(assertz_ref,M) :- sandbox_policy:sandbox_assertz(whitelist,actor,M,[],go(1,_,new),_).
modify(retract,M) :-
    sandbox_policy:sandbox_asserta(whitelist,actor,M,[],go(1,_,new)),
    sandbox_policy:sandbox_retract(whitelist,actor,M,[],go(1,_,new)).
modify(retractall,M) :- sandbox_policy:sandbox_retractall(whitelist,actor,M,[],go(1,atom,_)).
modify(abolish,M) :- sandbox_policy:sandbox_abolish(whitelist,actor,M,[],go/3).
modify(abolish2,M) :- sandbox_policy:sandbox_abolish(whitelist,actor,M,[],go,3).
verify_change(retract,Me,M) :- !,
    queue(Me,[tick(pair(1,1)),tick(done)]),take(M,2,done).
verify_change(retractall,_,M) :- !, \+take(M,2,_).
verify_change(Op,_,_) :- memberchk(Op,[abolish,abolish2]), !.
verify_change(_,Me,M) :- queue(Me,[tick(atom),tail]),take(M,2,new),next(tail).

ordered :-
    self(Me),setup_call_cleanup(install(Me,plain,M),traces(Me,M),isolation:cleanup_actor(Me)).
traces(Me,M) :-
    Rows=[tick(pair(1,1)),tick(pair(1,2)),tick(atom),tick(pair(4,_)),tick(pair(X,X)),tick(pair(_,_)),tick(_),other],
    forall((member(A,Rows),member(B,Rows),member(C,Rows),member(D,Rows)),
      (queue(Me,[A,B,C,D,tick(pair(9,9)),tick(last)]),
       (take(M,2,V) -> Result=got(V) ; Result=failed),
       drain(Left), T=trace(Result,Left), numbervars(T,0,_), writeq(T),nl)).
drain(Items) :- receive({X -> Items=[X|Xs], drain(Xs)},[timeout(0),on_timeout(Items=[])]).
