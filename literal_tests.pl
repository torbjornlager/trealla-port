% SPDX-License-Identifier: MIT
:- module(literal_tests,[run/1,ordered_trace/0]).
:- use_module('./actors.pl').
:- use_module(isolation, []).
:- use_module(sandbox_policy).

run(Variant) :-
    self(Me), source(Text),
    sandbox_prepare_options(whitelist,actor,actor_context,[src_text(Text)],Options),
    setup_call_cleanup(isolation:prepare_actor(Me,user,Options,M),
      (inspect(M,Variant), exercise(M,Me)), isolation:cleanup_actor(Me)),
    unchecked(Me),
    (Variant==compiled -> compiler_checks ; true),
    forall(member(Mode,[blacklist,whitelist]), public(Mode)),
    writeln('PASS literal receive').

source(Text) :-
    atomic_list_concat([
      'walk(0,X,X) :- !.',
      'walk(N,X,Y) :- K is N-1, receive({',
      '  add(A) if A>0 -> Z is X+A, walk(K,Z,Y) ;',
      '  double -> Z is X*2, walk(K,Z,Y) ;',
      '  stop -> Y=stopped',
      '}, [timeout(0),on_timeout(walk(K,missing,Y))]).',
      'choices(0,X) :- !, (X=a;X=b).',
      'choices(1,X) :- receive({next -> choices(0,X)}).',
      'choices(2,X) :- receive({next -> !, choices(0,X)}).',
      'choices(2,other).',
      'choices(3,X) :- receive({next -> choices(4,X); next -> X=wrong}).',
      'choices(5,X) :- receive({next -> choices(6,X)}).',
      'choices(6,_) :- throw(branch_error).',
      'poll(0,ok) :- !.',
      'poll(1,X) :- receive({go -> poll(0,X)}, [timeout(0)]).',
      'plain(X) :- receive({data(Y) -> X=Y}).',
      'later(X) :- receive({run -> later(X)}), X=done.'
    ],'\n',Text).

inspect(M,Variant) :-
    call(M:clause(walk(1,2,_),Stored)),
    term_to_atom(Stored,Atom),
    (Variant==compiled -> sub_atom(Atom,_,_,_,'$receive_tag')
    ; \+ sub_atom(Atom,_,_,_,'$receive_tag')),
    forall(member(H,[plain(_),later(_)]),
      (call(M:clause(H,B)),term_to_atom(B,S), \+ sub_atom(S,_,_,_,'$receive_tag'))),
    isolation:load_options_text(M,[src_predicates([walk/3])],Copy),
    \+ sub_atom(Copy,_,_,_,'$receive_tag'),
    \+ sub_atom(Copy,_,_,_,'$trealla_actor_'),
    writeln(inspected).

exercise(M,Me) :-
    send(Me,add(-1)), send(Me,add(4)), send(Me,double),
    isolation:run_actor_query(M,walk(2,1,10)),
    receive({add(-1) -> true},[timeout(0),on_timeout(fail)]),
    isolation:run_actor_query(M,walk(1,1,missing)),
    send(Me,stop), isolation:run_actor_query(M,walk(2,1,stopped)),
    send(Me,go), isolation:run_actor_query(M,poll(1,ok)),
    isolation:run_actor_query(M,poll(1,Z)), var(Z),
    writeln(selected),
    send(Me,next), findall(X,isolation:run_actor_query(M,choices(1,X)),[a,b]),
    send(Me,next), findall(X,isolation:run_actor_query(M,choices(2,X)),[a,b,other]),
    send(Me,next), \+ isolation:run_actor_query(M,choices(3,_)),
    send(Me,next), catch(isolation:run_actor_query(M,choices(5,_)),E,true),
    E==branch_error, receive({_ -> fail},[timeout(0),on_timeout(true)]),
    writeln(backtracked).

unchecked(Me) :-
    Text='dyn(Block) :- receive(Block). again :- receive({next -> again}).',
    sandbox_prepare_options(off,actor,actor_context,[src_text(Text)],Options),
    setup_call_cleanup(isolation:prepare_actor(Me,user,Options,M),
      (call(M:clause(again,B)), B==receive(M:{next -> M:again}),
       send(Me,data(42)), isolation:run_actor_query(M,dyn({data(V) -> true})), V==42),
      isolation:cleanup_actor(Me)).

public(Mode) :-
    catch(sandbox_check_goal(Mode,actor,actor_context,
          sandbox_policy:'$receive_tag'(_,1)),E,true),
    nonvar(E), E=error(permission_error(call,sandboxed,_),_),
    Text='loop(x,X) :- receive({msg(V) -> loop(V,X)}). loop(done,X) :- X=ok. test :- clause(loop(x,X),B), B=receive({msg(V) -> loop(W,Y)}), var(V), V==W, var(X), X==Y, self(Me), send(Me,msg(done)), loop(x,ok).',
    sandbox_prepare_spawn(Mode,actor,actor_context,test,
      [src_text(Text),monitor(true)],Prepared,Options),
    spawn(Prepared,Pid,Options),
    receive({down(Pid,Pid,Reason) -> true},[timeout(4),on_timeout(throw(hung(Mode)))]),
    (Reason==true -> writeln(Mode); throw(public_failed(Mode,Reason))).

% Compare the complete result and residual queue across ordered inputs.
ordered_trace :-
    Text='pick(0,[]) :- !. pick(N,[H|T]) :- K is N-1, receive({item(X) if X>0 -> H=pos(X), pick(K,T) ; item(0) -> H=zero, pick(K,T) ; stop -> H=done, T=[]}, [timeout(0),on_timeout((H=miss,pick(K,T)))]).',
    sandbox_prepare_options(whitelist,actor,actor_context,[src_text(Text)],Options),
    self(Me), Rows=[item(-1),item(0),item(1),stop,other],
    setup_call_cleanup(isolation:prepare_actor(Me,user,Options,M),
      forall((member(A,Rows),member(B,Rows),member(C,Rows),member(D,Rows)),
        (send(Me,A),send(Me,B),send(Me,C),send(Me,D),
         isolation:run_actor_query(M,pick(3,Result)),drain(Left),
         writeq(trace(Result,Left)),nl)),
      isolation:cleanup_actor(Me)).

drain(Rows) :-
    receive({X -> Rows=[X|Rest],drain(Rest)},[timeout(0),on_timeout(Rows=[])]).

compiler_checks :-
    % Do not submit a variable clause tree to the older sandbox validator.
    % Test only the new pass here, including improper/open source syntax.
    sandbox_policy:compile_receive(loop,receive(B),R),var(B),R==receive(B),
    sandbox_policy:compile_receive(loop,receive({a->loop;Tail}),R1),
    var(Tail), R1==receive({a->loop;Tail}),
    sandbox_policy:compile_receive(loop,receive({a->loop},Opts),R2),
    var(Opts), R2==receive({a->loop},Opts),
    sandbox_policy:compile_receive(loop,receive({a->loop},[O]),R3),
    var(O), R3==receive({a->loop},[O]),
    % A similar hand-written dispatch is not a compiler marker.
    G=(receive(m:{x -> m:(Tag=1)}),(Tag==1->loop;true)),
    sandbox_policy:restore_receive(m,G,Original), G==Original, var(Tag).
