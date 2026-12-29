% SPDX-License-Identifier: MIT

:- module(sandbox_policy,
       [ normalize_sandbox_mode/2,
         sandbox_check_goal/4,
         sandbox_prepare_goal/5,
         sandbox_prepare_spawn/7,
         sandbox_prepare_session_call/7,
         sandbox_prepare_options/5,
         sandbox_call/5,
         sandbox_call/6,
         sandbox_call/7,
         sandbox_call/8,
         sandbox_call/9,
         sandbox_call/10,
         sandbox_call/11,
         sandbox_call/12,
         sandbox_spawn/7,
         sandbox_toplevel_spawn/6,
         sandbox_server_spawn/8,
         sandbox_server_upgrade/7,
         sandbox_library/5,
         sandbox_supervisor_call/5,
         sandbox_toplevel_call/7,
         sandbox_toplevel_synch/9,
         sandbox_yield/7,
         sandbox_control_catch/4,
         sandbox_format/2,
         sandbox_time/2,
         sandbox_sleep/1,
         sandbox_between/3,
         sandbox_atom_string/2,
         sandbox_random_member/2,
         sandbox_clause/6,
         sandbox_assert/5,
         sandbox_assert/6,
         sandbox_asserta/5,
         sandbox_asserta/6,
         sandbox_assertz/5,
         sandbox_assertz/6,
         sandbox_retract/5,
         sandbox_retractall/5,
         sandbox_abolish/5,
         sandbox_abolish/6
       ]).

/** <module> Trealla sandbox and Web Prolog public policy

Trealla v3.13.2 provides `library(sandbox)`. This module layers Web Prolog's
profiles, actor capabilities, source-option policy, and scoped mutation rules
on top of its native safe-goal analysis. Opaque meta-calls still pass through
runtime guards because their targets are not known during admission.

`blacklist` preserves ordinary Prolog except for explicitly dangerous
families. `whitelist` additionally permits only a conservative catalog of
pure predicates, actor operations admitted by the active profile, and
predicates defined by the submitted source. `off` performs profile checks but
does not apply sandbox policy.  This is defense in depth; OS containment is
still required for an internet-facing node.
*/

:- use_module(runtime_text, [packed_string/1]).
:- use_module(library(error)).
:- use_module(integer_relations,[succ/2]).
:- use_module(supervisor_admission,[supervisor_spec_goals/2]).
:- use_module(library(sandbox), []).
:- use_module(profile_policy).
:- use_module(isolation).
:- use_module(resource_policy).
:- use_module(source_policy).

% Source text is parsed in this module before it is installed in an actor's
% private module.  Keep the public actor syntax available at that boundary;
% Trealla does not implicitly import these operators from actors.pl here.
:- op(800,  xfx, !).
:- op(200,  xfx, @).
:- op(1000, xfy, if).


                 /*******************************
                 *            MODES              *
                 *******************************/

normalize_sandbox_mode(off, off) :- !.
normalize_sandbox_mode(blacklist, blacklist) :- !.
normalize_sandbox_mode(whitelist, whitelist) :- !.
normalize_sandbox_mode(on, whitelist) :- !.
normalize_sandbox_mode(demo, whitelist) :- !.
normalize_sandbox_mode(strict, whitelist) :- !.
normalize_sandbox_mode(Mode, _) :-
    throw(error(domain_error(node_sandbox_mode, Mode),
                context(sandbox_policy:normalize_sandbox_mode/2,
                        'expected off, blacklist, or whitelist (on/demo/strict alias whitelist)'))).


                 /*******************************
                 *         PUBLIC CHECKS         *
                 *******************************/

sandbox_check_goal(Mode0, Profile, Module, Goal) :-
    normalize_sandbox_mode(Mode0, Mode),
    profile_check_goal(Profile, Goal),
    ( Mode == off -> true
    ; sandbox_check_goal_(Mode, Profile, Module, [], Goal)
    ).

sandbox_prepare_goal(Mode0, Profile, Module, Goal0, Goal) :-
    normalize_sandbox_mode(Mode0, Mode),
    profile_check_goal(Profile, Goal0),
    ( Mode == off -> Goal = Goal0
    ; sandbox_check_goal_(Mode, Profile, Module, [], Goal0),
      rewrite_goal(Mode, Profile, Module, [], Goal0, Goal)
    ).

sandbox_prepare_spawn(Mode0, Profile, Module, Goal0, Options0,
                      Goal, Options) :-
    normalize_sandbox_mode(Mode0, Mode),
    must_be(list, Options0),
    profile_check_spawn_options(Profile, Options0),
    resolve_source_options(Options0, ResolvedOptions),
    check_source_options_size(ResolvedOptions),
    ( Mode == off -> Goal = Goal0, Options = ResolvedOptions
    ; prepare_source_options(Mode, Profile, ResolvedOptions, LocalOptions, AppPIs),
      check_spawn_options(Options0),
      profile_check_goal(Profile, Goal0),
      sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal0),
      rewrite_goal(Mode, Profile, Module, AppPIs, Goal0, LocalGoal),
      % Validate here, but let the receiving node lower public code for its
      % own engine. Trealla's private helpers are not portable wire goals.
      ( memberchk(node(Node0), ResolvedOptions),
        source_policy:uri_atom(Node0, Node), Node \== localhost
      -> Goal = Goal0, Options = ResolvedOptions
      ; Goal = LocalGoal, Options = LocalOptions )
    ).

sandbox_prepare_options(Mode0, Profile, _Module, Options0, Options) :-
    normalize_sandbox_mode(Mode0, Mode),
    must_be(list, Options0),
    profile_check_spawn_options(Profile, Options0),
    resolve_source_options(Options0, ResolvedOptions),
    check_source_options_size(ResolvedOptions),
    ( Mode == off -> Options = ResolvedOptions
    ; prepare_source_options(Mode, Profile, ResolvedOptions, Options, _),
      check_spawn_options(Options0)
    ).

% Called only after the transport resolves and authorizes the target session.
% A call does not install source: its whitelist comes from that session's
% validated private definitions, never declarations supplied in call options.
sandbox_prepare_session_call(Mode0, Profile, Pid, Goal0, Options, Goal, Options) :-
    normalize_sandbox_mode(Mode0, Mode),
    must_be(list, Options),
    forall(member(Option,Options),check_session_call_option(Option)),
    profile_check_goal(Profile, Goal0),
    ( Mode == off -> Goal = Goal0
    ; isolation:actor_application_predicates(Pid, AppPIs),
      sandbox_check_goal_(Mode, Profile, actor_context, AppPIs, Goal0),
      rewrite_goal(Mode, Profile, actor_context, AppPIs, Goal0, Goal)
    ).

check_session_call_option(Option) :-
    must_be(nonvar,Option),
    ( compound(Option),functor(Option,Name,_),
      memberchk(Name,[src_text,src_list,src_predicates,src_uri])
    -> throw(error(domain_error(toplevel_call_option,Option),toplevel_call/3))
    ; true ).


                 /*******************************
                 *          GOAL WALKER          *
                 *******************************/

sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs, Goal) :-
    var(Goal),
    !.
% A copied, already-checked constructor retains exactly the current policy
% and source context. Private helpers cannot inject a different mode/module.
sandbox_check_goal_(Mode,Profile,Module,_AppPIs,
                    statechart_actor:statechart_spawn_in(Mode,Profile,Module,_,_)) :- !.
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs,
                    sandbox_policy:sandbox_format(Format, _Args)) :-
    !,
    % A src_predicates/1 child may receive clauses that were already rewritten
    % when its parent session loaded them.  This one qualified runtime helper
    % is capability-free and applies its own runtime format guard.
    reject_format_meta_call(Format).
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs,
                    sandbox_policy:sandbox_sleep(_Seconds)) :-
    !.
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs,
                    sandbox_policy:sandbox_between(_Low, _High, _Value)) :-
    !.
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs,
                    sandbox_policy:sandbox_atom_string(_Atom, _String)) :-
    !.
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs,
                    sandbox_policy:sandbox_random_member(_Element, _List)) :-
    !.
sandbox_check_goal_(Mode, Profile, Module, AppPIs,
                    sandbox_policy:sandbox_time(_Context, Goal)) :-
    !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal).
sandbox_check_goal_(Mode, Profile, Module, AppPIs,
                    sandbox_policy:sandbox_control_catch(_,Goal,_,Recover)) :-
    !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal),
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Recover).
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs,
                    clause(Head, Body)) :-
    !,
    allow_application_clause_goal(Head, Body).
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs, read(_Term)) :-
    !.
sandbox_check_goal_(Mode, Profile, Module, AppPIs, Qualified:Goal) :-
    atom(Qualified),
    !,
    ( permitted_qualified_module(Qualified), known_actor_goal(Goal)
    -> sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal)
    ; throw_sandbox(call, Qualified:Goal, module_qualification)
    ).
sandbox_check_goal_(_Mode, _Profile, _Module, _AppPIs, Qualified:Goal) :-
    !,
    throw_sandbox(call, Qualified:Goal, module_qualification).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, (A,B)) :- !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, A),
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, B).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, (A;B)) :- !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, A),
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, B).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, (A->B)) :- !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, A),
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, B).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, (\+ A)) :- !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, A).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, receive(Clauses)) :- !,
    check_receive(Mode, Profile, Module, AppPIs, Clauses, []).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, receive(Clauses,Options)) :- !,
    check_receive(Mode, Profile, Module, AppPIs, Clauses, Options).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, spawn(Goal)) :- !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, spawn(Goal,_Pid)) :- !,
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, spawn(Goal,_Pid,Options)) :- !,
    check_nested_spawn(Mode, Profile, Module, AppPIs, Goal, Options).
% Library arities refer to the completed closure, not its prefix predicate.
sandbox_check_goal_(Mode,Profile,Module,AppPIs,forall(Generate,Test)) :- !,
    check_library_callback(Mode,Profile,Module,AppPIs,Generate),
    ( Generate == fail -> true
    ; check_library_callback(Mode,Profile,Module,AppPIs,Test) ).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal) :-
    isolation:library_callback(Goal,Closure,Extra), !,
    ( var(Closure) -> check_meta_instantiation(Mode,Goal,[Closure])
    ; callable(Closure) ->
      copy_term(Closure,Checked), length(Arguments,Extra),
      completed_call_goal(Checked,Arguments,Complete),
      profile_check_goal(Profile,Complete),
      sandbox_check_goal_(Mode,Profile,Module,AppPIs,Complete)
    ; true ).
% call/N appends arguments before selecting the admitted predicate. Inspect a
% copy so checking a closure never instantiates application arguments.
sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal) :-
    nonvar(Goal), functor(Goal,call,Arity), Arity >= 2, Arity =< 8, !,
    Goal =.. [call,Closure|Extra],
    check_meta_instantiation(Mode,Goal,[Closure]),
    check_leaf(Mode,Module,AppPIs,Goal),
    ( callable(Closure)
    -> copy_term(Closure-Extra,Checked-Arguments),
       completed_call_goal(Checked,Arguments,Complete),
       profile_check_goal(Profile,Complete),
       sandbox_check_goal_(Mode,Profile,Module,AppPIs,Complete)
    ; sandbox_check_goal_(Mode,Profile,Module,AppPIs,Closure)
    ).
sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal) :-
    meta_goal_parts(Goal, Nested),
    !,
    check_meta_instantiation(Mode, Goal, Nested),
    check_leaf(Mode, Module, AppPIs, Goal),
    check_nested(Mode, Profile, Module, AppPIs, Nested).
sandbox_check_goal_(Mode, _Profile, Module, AppPIs, Goal) :-
    check_leaf(Mode, Module, AppPIs, Goal).

% Qualification remains around the completed predicate so private-module
% denial cannot be bypassed by turning ':' into a larger ordinary functor.
completed_call_goal(Module:Closure, Extra, Module:Complete) :- !,
    (callable(Closure) -> completed_call_goal(Closure,Extra,Complete)
    ; Complete=Closure).
completed_call_goal(Closure, Extra, Complete) :-
    Closure =.. Parts, append(Parts,Extra,Full), Complete =.. Full.

check_library_callback(Mode,Profile,Module,AppPIs,Goal) :-
    ( var(Goal) -> check_meta_instantiation(Mode,forall(Goal,_),[Goal])
    ; callable(Goal) -> sandbox_check_goal_(Mode,Profile,Module,AppPIs,Goal)
    ; true ).

check_nested(_, _, _, _, []).
check_nested(Mode, Profile, Module, AppPIs, [Goal|Goals]) :-
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal),
    check_nested(Mode, Profile, Module, AppPIs, Goals).

check_meta_instantiation(whitelist, Goal, Nested) :-
    contains_variable_goal(Nested),
    !,
    throw_sandbox(call, Goal, opaque_meta_call).
check_meta_instantiation(_, _, _).

contains_variable_goal([Goal|_]) :- var(Goal), !.
contains_variable_goal([_|Goals]) :- contains_variable_goal(Goals).

meta_goal_parts(call(Goal), [Goal]).
meta_goal_parts(call(Goal,_), [Goal]).
meta_goal_parts(call(Goal,_,_), [Goal]).
meta_goal_parts(call(Goal,_,_,_), [Goal]).
meta_goal_parts(call(Goal,_,_,_,_), [Goal]).
meta_goal_parts(call(Goal,_,_,_,_,_), [Goal]).
meta_goal_parts(call(Goal,_,_,_,_,_,_), [Goal]).
meta_goal_parts(call(Goal,_,_,_,_,_,_,_), [Goal]).
meta_goal_parts(once(Goal), [Goal]).
meta_goal_parts(ignore(Goal), [Goal]).
meta_goal_parts(catch(Goal,_,Recover), [Goal,Recover]).
meta_goal_parts(setup_call_cleanup(Setup,Goal,Cleanup), [Setup,Goal,Cleanup]).
meta_goal_parts(call_cleanup(Goal,Cleanup), [Goal,Cleanup]).
meta_goal_parts(forall(Generate,Test), [Generate,Test]).
meta_goal_parts(findall(_,Goal,_), [Goal]).
meta_goal_parts(findnsols(_,_,Goal,_), [Goal]).
meta_goal_parts(bagof(_,Goal,_), [Goal]).
meta_goal_parts(setof(_,Goal,_), [Goal]).
meta_goal_parts(time(Goal), [Goal]).
meta_goal_parts(spawn(Goal), [Goal]).
meta_goal_parts(spawn(Goal,_), [Goal]).
meta_goal_parts(spawn(Goal,_,_), [Goal]).
meta_goal_parts(parallel(Goals), Goals) :- is_list(Goals).
meta_goal_parts(first_solution(_,Goals), Goals) :- is_list(Goals).
meta_goal_parts(first_solution(_,Goals,_), Goals) :- is_list(Goals).
meta_goal_parts(toplevel_call(_,Goal), [Goal]).
meta_goal_parts(toplevel_call(_,Goal,_), [Goal]).
meta_goal_parts(toplevel_call_synch(_,Goal,_),[Goal]).
meta_goal_parts(toplevel_call_synch(_,Goal,_,_),[Goal]).
meta_goal_parts(supervisor_spawn(Specs,_), Goals) :-
    supervisor_spec_goals(Specs, Goals).
meta_goal_parts(supervisor_spawn(Specs,_,_), Goals) :-
    supervisor_spec_goals(Specs, Goals).
meta_goal_parts(supervisor_spawn_child(_,Spec,_), Goals) :-
    supervisor_spec_goals([Spec], Goals).

check_nested_spawn(whitelist, _Profile, _Module, _AppPIs, _Goal, Options) :-
    var(Options), !,
    throw_sandbox(option, Options, opaque_spawn_options).
check_nested_spawn(Mode, Profile, Module, AppPIs, Goal, Options) :-
    ( is_list(Options)
    -> % Admission must neither bind application variables nor demand source
       % that preceding query goals have not constructed yet. This copy is
       % inspected only; the runtime guard receives the original terms.
       copy_term(Goal-Options, CheckGoal-CheckOptions),
       nested_source_admission_options(CheckOptions, AdmissionOptions, Deferred),
       profile_check_spawn_options(Profile, AdmissionOptions),
       check_spawn_options(CheckOptions),
       nested_source_predicate_indicators(AdmissionOptions, DeferredPIs),
       append(AppPIs, DeferredPIs, NestedAppPIs)
    ; CheckGoal = Goal, Deferred = false, NestedAppPIs = AppPIs
    ),
    % With unknown source, whitelist membership of its child predicates is
    % not decidable yet. Still reject known forbidden operations now. The
    % rewritten sandbox_spawn/7 retains Mode and checks the actual source
    % and child goal under that original policy before actors:spawn/3.
    ( Mode == whitelist, Deferred == true -> CheckMode = blacklist
    ; CheckMode = Mode ),
    sandbox_check_goal_(CheckMode, Profile, Module, NestedAppPIs, CheckGoal).

nested_source_admission_options([], [], false).
nested_source_admission_options([Option|Options], [Admission|Rest], Deferred) :-
    ( nonvar(Option), Option = src_list(Terms), \+ ground(Terms)
    -> Admission = src_list([]), Deferred = true
    ; nonvar(Option), Option = src_text(Text), var(Text)
    -> Admission = src_text(''), Deferred = true
    ; nonvar(Option), Option = src_uri(_)
    -> Admission = Option, Deferred = true
    ; Admission = Option, Deferred = TailDeferred
    ),
    nested_source_admission_options(Options, Rest, TailDeferred).

nested_source_predicate_indicators([], []).
nested_source_predicate_indicators([src_predicates(PIs)|Options], All) :- !,
    must_be(list, PIs),
    maplist(check_declared_pi, PIs),
    append(PIs, Rest, All),
    nested_source_predicate_indicators(Options, Rest).
nested_source_predicate_indicators([src_text(Text)|Options], All) :- !,
    source_text_terms(Text,Terms),
    nested_literal_predicate_indicators(Terms,Options,All).
nested_source_predicate_indicators([src_list(Terms)|Options], All) :- !,
    must_be(list,Terms),
    nested_literal_predicate_indicators(Terms,Options,All).
nested_source_predicate_indicators([_|Options], PIs) :-
    nested_source_predicate_indicators(Options, PIs).

nested_literal_predicate_indicators(Terms0,Options,All) :-
    normalize_source_terms(Terms0,Terms),
    source_predicate_indicators(Terms,Here),
    nested_source_predicate_indicators(Options,Rest),
    append(Here,Rest,All).

check_receive(Mode, Profile, Module, AppPIs, Braced, Options) :-
    receive_term(Braced, Clauses),
    check_receive_clauses(Mode, Profile, Module, AppPIs, Clauses),
    check_receive_options(Mode, Profile, Module, AppPIs, Options).

receive_term({Clauses}, Clauses) :- !.
receive_term(Clauses, Clauses).

check_receive_clauses(M,P,C,A,(Clause;Clauses)) :- !,
    check_receive_clauses(M,P,C,A,Clause), check_receive_clauses(M,P,C,A,Clauses).
check_receive_clauses(M,P,C,A,(Head->Body)) :- !,
    check_receive_head(M,P,C,A,Head), sandbox_check_goal_(M,P,C,A,Body).
check_receive_clauses(_,_,_,_,_).

check_receive_head(M,P,C,A,Head) :-
    nonvar(Head), Head = if(_Pattern,Guard), !,
    sandbox_check_goal_(M,P,C,A,Guard).
check_receive_head(_,_,_,_,_).

check_receive_options(_,_,_,_,Options) :- var(Options), !.
check_receive_options(M,P,C,A,Options) :-
    ( is_list(Options) -> check_receive_option_list(M,P,C,A,Options) ; true ).

check_receive_option_list(_,_,_,_,[]).
check_receive_option_list(M,P,C,A,[on_timeout(Goal)|Options]) :- !,
    sandbox_check_goal_(M,P,C,A,Goal), check_receive_option_list(M,P,C,A,Options).
check_receive_option_list(M,P,C,A,[_|Options]) :- check_receive_option_list(M,P,C,A,Options).

check_leaf(Mode, Module, AppPIs, Goal) :-
    ( forbidden_goal(Goal, Category)
    -> throw_sandbox(call, Goal, Category)
    ; special_goal_check(Mode, Module, AppPIs, Goal)
    -> true
    ; Mode == whitelist,
      \+ whitelist_goal(Module, AppPIs, Goal)
    -> throw_sandbox(call, Goal, not_whitelisted)
    ; true
    ).

special_goal_check(blacklist, _Module, _AppPIs, Goal) :-
    dynamic_clause_goal(Goal, Clause),
    var(Clause),
    !.
special_goal_check(_Mode, _Module, _AppPIs, Goal) :-
    dynamic_clause_goal(Goal, Clause),
    !,
    check_asserted_clause_head(Clause),
    clause_body(Clause, Body),
    ( Body == true -> true ; \+ forbidden_goal(Body, _) ).
special_goal_check(_Mode, _Module, _AppPIs, retract(Head)) :- !,
    ( var(Head) -> true ; check_clause_head(Head) ).
special_goal_check(_Mode, _Module, _AppPIs, retractall(Head)) :- !,
    ( var(Head) -> true ; check_clause_head(Head) ).
special_goal_check(_Mode, _Module, _AppPIs, abolish(PI)) :- !,
    ( var(PI) -> true ; check_mutable_pi(PI) ).
special_goal_check(_Mode, _Module, _AppPIs, abolish(Name, Arity)) :- !,
    ( ( var(Name) ; var(Arity) ) -> true
    ; check_mutable_pi(Name/Arity)
    ).
special_goal_check(_, _, _, format(Format)) :- !,
    reject_format_meta_call(Format).
special_goal_check(_, _, _, format(Format, _)) :- !,
    reject_format_meta_call(Format).
special_goal_check(_, _, _, format(_, Format, _)) :- !,
    reject_format_meta_call(Format).

dynamic_clause_goal(assert(Clause), Clause).
dynamic_clause_goal(assert(Clause,_), Clause).
dynamic_clause_goal(asserta(Clause), Clause).
dynamic_clause_goal(asserta(Clause,_), Clause).
dynamic_clause_goal(assertz(Clause), Clause).
dynamic_clause_goal(assertz(Clause,_), Clause).

clause_body((_Head :- Body), Body) :- !.
clause_body(_, true).

check_asserted_clause_head((Head :- _)) :- !, check_clause_head(Head).
check_asserted_clause_head(Head) :- check_clause_head(Head).

permitted_qualified_module(actors).
permitted_qualified_module(toplevel_actors).

known_actor_goal(Goal) :-
    callable(Goal), functor(Goal, Name, Arity),
    actor_safe_pi(Name/Arity).


                 /*******************************
                 *         SOURCE POLICY         *
                 *******************************/

prepare_source_options(Mode, Profile, Options0, Options, AppPIs) :-
    materialize_source_options(Options0, PlainOptions, Terms0),
    normalize_source_terms(Terms0, Terms),
    source_predicate_indicators(Terms, AppPIs),
    validate_rewrite_source_terms(Mode, Profile, actor_context, AppPIs,
                                  Terms, Rewritten),
    body_rules(Mode, Rewritten, AppPIs, Rules),
    ( Rules == [] -> Options = PlainOptions
    ; Options = [src_list(Rules)|PlainOptions]
    ).

% Specialize only a closed pair of rules with a first-argument base case.
% Keep the original head and the first =/2 observable on every public call.
% Only an already selected, ground value can enter the extra clause.
body_rules(whitelist, [Base, (Head :- Body)], PIs,
           [Base, (Head :- Public), ('$actor_unpack'(Fast) :- Loop)]) :-
    nonvar(Body), Body = (First, Rest), nonvar(First),
    First = (S = Value), var(S), compound(Value),
    source_head(Base, Stop), functor(Head,F,A), A >= 2, functor(Stop,F,A),
    arg(1,Stop,End), integer(End),
    builtin_in_source((=)/2,PIs), builtin_in_source((==)/2,PIs),
    builtin_in_source(findall/3,PIs),
    Head =.. [_|Args], payload_position(Args,S,1,Index), Index > 1,
    term_variables(Head,Variables), length(Variables,A),
    term_variables((Value,Rest),Later), \+ same_variable(Later,S),
    term_variables(Value,Fields), Fields = [_|_],
    \+ (member(Y,Fields),same_variable(Variables,Y)),
    body_tail(Rest,Other,Worker,End,Index,Head,Fields,Head,PIs),
    Public = (First,Other),
    copy_term((Head,S,Value,Worker),(Fast,X,Pattern,Loop)), X = Pattern, !.
body_rules(_, Rules, _, Rules).

% The rest of the head must be linear variables. The slot is S or f(S).
payload_position([Arg|Args],S,I,Index) :-
    (   Arg == S ; compound(Arg), functor(Arg,_,1), arg(1,Arg,X), X == S ), !,
    all_vars(Args), Index = I.
payload_position([Arg|Args],S,I,Index) :-
    var(Arg), J is I+1, payload_position(Args,S,J,Index).
all_vars([]).
all_vars([X|Xs]) :- var(X), all_vars(Xs).

body_tail((Wait,Call),(Inline,Branch),Worker,End,I,Head,Fields,Seen,PIs) :-
    nonvar(Wait), Wait = Mod:Entry, Mod == actors, nonvar(Entry),
    Entry = '$receive_binding'(Pat,Form), nonvar(Call),
    functor(Head,F,A), functor(Call,F,A), arg(1,Call,K), arg(I,Call,X),
    var(X), term_variables(Pat,Vars), same_variable(Vars,X),
    term_variables(Seen,Earlier), \+ same_variable(Earlier,X),
    scalar_fields(Fields,Seen), !,
    compound_wait(Pat,Form,_,Inline),
    % Trealla marks the final goal of a parsed term as a tail call.
    % Read only a constant template, never interpolate application text.
    read_term_from_atom('''$actor_unpack''(_).',Next,[]),
    Next = '$actor_unpack'(Call),
    body_branch(K,End,X,Call,Next,Branch),
    (   Vars = [Only], Only == X, acyclic_term(Pat),
        counter_bound(Seen,K), builtin_in_source((is)/2,PIs)
    ->  payload_step(Pat,X,K,End,Call,Next,Branch,Worker)
    ;   Worker = (Inline,Branch)
    ).
body_tail((A,B),(A,C),(A,D),End,I,Head,Fields,Seen,PIs) :-
    nonvar(B), body_tail(B,C,D,End,I,Head,Fields,(Seen,A),PIs).

% Inspect only unconditional prefix goals. A successful is/2 fixes the
% counter before the receive. No unbound argument can skip the base case.
counter_bound((Earlier,Goal),K) :-
    (   nonvar(Goal), Goal = (Lhs is _), Lhs == K
    ->  true
    ;   nonvar(Earlier), counter_bound(Earlier,K)
    ).

% Only the private copy gets this tail. The sole variable of the pattern
% is fresh. A successful protected read commits exactly one ground,
% acyclic value. On a miss use the full wait and the original dispatch.
payload_step(Pat,X,K,End,Call,Next,Branch,
    ( ( sandbox_policy:'$payload_depth'
      -> findall(X,actors:payload_read(Pat,X),Answers)
      ;  Answers = [] ),
      ( Answers == []
      -> actors:'$receive_pattern'(Pat), Branch
      ;  Answers = [X], (K == End -> Call ; Next)
      )
    )).

'$payload_depth' :- statistics(choices,Depth), Depth < 255.

body_branch(K,End,X,Call,Next,
            ( sandbox_policy:'$ordinary_call'(K,End,X)
            -> Call ; Next )).
'$ordinary_call'(K,End,X) :-
    \+ (integer(K), K \== End, acyclic_term(X), ground(X)).

public_tail(Branch,Call) :-
    nonvar(Branch), Branch = (If ; _), nonvar(If),
    If = (Guard -> Call),
    nonvar(Guard), Guard = M:Goal, M == sandbox_policy, nonvar(Goal),
    Goal = '$ordinary_call'(K,End,X), nonvar(Call),
    body_branch(K,End,X,Call,'$actor_unpack'(Call),Expected),
    Branch == Expected, !.
public_tail(Call,Call).

% Before any checked mutation, prepend a permanent forwarding rule.
% This check is on mutation, not at each receive. Dispatch and invalidation
% then use the same logical update view as other calls into the actor.
changing(Module) :-
    (   current_predicate(Module:'$actor_source_pi'/1),
        call(Module:'$actor_source_pi'('$actor_unpack'/1)),
        call(Module:clause('$actor_unpack'(Stored),Body))
    ->  (   Body == (!,Stored)
        ->  true
        ;   functor(Stored,F,A), functor(Public,F,A),
            asserta(Module:('$actor_unpack'(Public) :- !, Public))
        )
    ;   true
    ).

materialize_source_options([], [], []).
materialize_source_options([Option|Options0], Options, Terms) :-
    ( Option = src_text(Text)
    -> source_text_terms(Text, Here), Options = Rest
    ; Option = src_list(Here)
    -> must_be(list, Here), Options = Rest
    ; Option = src_uri(URI)
    -> throw(error(domain_error(resolved_source_option, src_uri(URI)),
                   sandbox_policy:sandbox_prepare_options/5))
    ; Option = src_predicates(PIs)
    -> throw(error(permission_error(copy, server_predicates, PIs),
                   context(sandbox_policy:sandbox_prepare_options/5,
                           'public src_predicates/1 must be materialized by the sending node')))
    ; Options = [Option|Rest], Here = []
    ),
    materialize_source_options(Options0, Rest, Tail),
    append(Here, Tail, Terms).

source_text_terms(Text0, Terms) :-
    source_text_atom(Text0, Text),
    setup_call_cleanup(open_string(Text, Stream),
                       read_source_terms(Stream, Terms), close(Stream)).

source_text_atom(Text, Text) :- atom(Text), !.
source_text_atom(Text, Atom) :- packed_string(Text), !, atom_chars(Atom, Text).
source_text_atom(Text, Atom) :- is_list(Text), !,
    ( Text = [C|_], integer(C) -> atom_codes(Atom, Text)
    ; atom_chars(Atom, Text)
    ).
source_text_atom(Text, _) :- throw(error(type_error(text, Text), src_text/1)).

read_source_terms(Stream, Terms) :-
    read_term(Stream, Term, []),
    ( Term == end_of_file -> Terms = []
    ; Terms = [Term|Rest], read_source_terms(Stream, Rest)
    ).

normalize_source_terms([], []).
normalize_source_terms([Term0|Terms0], Terms) :-
    ( Term0 = (_ --> _) -> expand_term(Term0, Expanded), term_list(Expanded, Here)
    ; Here = [Term0]
    ),
    normalize_source_terms(Terms0, Rest),
    append(Here, Rest, Terms).

term_list([], []) :- !.
term_list([Term|Terms], [Term|Terms]) :- !.
term_list(Term, [Term]).

source_predicate_indicators(Terms, PIs) :-
    findall(PI, (member(Term, Terms), source_indicator(Term, PI)), Raw),
    sort(Raw, PIs).

% A permitted discontiguous declaration defines an application predicate even
% when there are no clauses. Do not infer admission for other directives.
source_indicator((:- discontiguous(Decl)), PI) :- !,
    discontiguous_indicator(Decl, PI).
source_indicator(Term, PI) :- source_head(Term, Head), head_pi(Head, PI).
discontiguous_indicator(Decl, PI) :-
    must_be(nonvar, Decl),
    ( Decl = (A,B)
    -> (discontiguous_indicator(A, PI); discontiguous_indicator(B, PI))
    ; check_mutable_pi(Decl), PI = Decl
    ).

source_head((:- _), _) :- !, fail.
source_head((Head :- _), Head) :- !.
source_head(Head, Head).

head_pi(Head, Name/Arity) :-
    check_clause_head(Head), functor(Head, Name, Arity).

validate_rewrite_source_terms(_, _, _, _, [], []).
validate_rewrite_source_terms(Mode, Profile, Module, AppPIs,
                              [Term0|Terms0], [Term|Terms]) :-
    validate_rewrite_source_term(Mode, Profile, Module, AppPIs, Term0, Term),
    validate_rewrite_source_terms(Mode, Profile, Module, AppPIs, Terms0, Terms).

validate_rewrite_source_term(_Mode, _Profile, _Module, _AppPIs,
                             (:- Directive), (:- Directive)) :- !,
    safe_source_directive(Directive).
validate_rewrite_source_term(Mode, Profile, Module, AppPIs,
                             (Head :- Body0), (Head :- Body)) :- !,
    check_clause_head(Head),
    profile_check_goal(Profile, Body0),
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Body0),
    rewrite_goal(Mode, Profile, Module, AppPIs, Body0, Checked),
    compile_receive(Head, Checked, AppPIs, Body).
validate_rewrite_source_term(_Mode, _Profile, _Module, _AppPIs, Fact, Fact) :-
    check_clause_head(Fact).

% After sandbox validation and rewriting, move only direct recursive calls out of the
% last literal receive. All prefixes (including cuts) stay inside call/1.
% The selector has no access to the private tag until a message commits.
compile_receive(Head, Body, Compiled) :-
    compile_receive(Head, Body, [], Compiled).

compile_receive(Head, Body, PIs, Compiled) :-
    functor(Head, F, A),
    receive_suffix(compile(F,A), Body, Compiled, _, source(PIs,Head,Head)), !.
compile_receive(_, Body, _, Body).

% Hide the generated dispatch from clause/2 and src_predicates/1. Walk the
% same spine and check tag identity without binding any source variables.
restore_receive(M, Body, Source) :-
    receive_suffix(restore(M), Body, Source, _, []), !.
restore_receive(_, Body, Body).

% A blocking arm with only a recursive call has no alternative success
% path. A private entry point doubles as the marker for source recovery.
% Keep the two source forms distinguishable for reflection and export.
blocking_arm(Goal, Head, Action) :-
    nonvar(Goal), Goal = receive(Block), nonvar(Block), Block = {Arm},
    nonvar(Arm), Arm = (Head -> Action), nonvar(Head), \+ functor(Head, if, 2).

receive_suffix(compile(F,A), Goal, (Wait,Call), direct, Context) :-
    blocking_arm(Goal, Head, Call), nonvar(Call), functor(Call,F,A), !,
    binding_entry(Head, Call, Context, arm, '$receive_pattern'(Head), Wait).
receive_suffix(compile(F,A), Body, (Wait,Call), direct, Context) :-
    nonvar(Body), Body = (First,Call), nonvar(Call), functor(Call,F,A),
    blocking_arm(First, Head, Action), Action == true,
    Context = source(PIs,_,_), builtin_in_source(true/0, PIs), !,
    binding_entry(Head, Call, Context, then, '$receive_then'(Head), Wait).
receive_suffix(restore(M), Body, Source, direct, _) :-
    nonvar(Body), Body = (First,Action), nonvar(First),
    original_entry(First, Entry), public_tail(Action,Call),
    (   (Entry = '$receive_pattern'(Head) ; Entry = '$receive_binding'(Head,Form), Form == arm)
    ->  Source = receive(M:{Head -> M:Call})
    ;   (Entry = '$receive_then'(Head) ; Entry = '$receive_binding'(Head,Form), Form == then),
        Source = (receive(M:{Head -> M:true}),Call)
    ), !.
receive_suffix(Mode, Body, Result, Kind, Context) :-
    nonvar(Body),
    (   Mode = restore(M), Body = (Select,Dispatch),
        nonvar(Dispatch), Dispatch = (Test -> _ ; _),
        nonvar(Test), Test = (Tag == First), First == 1, var(Tag),
        receive_select(restore(M), Select, Result, Tag, 1, _, Dispatch, EndCases),
        EndCases == true
    ->  Kind = tagged
    ;   Body = (Prefix,Tail)
    ->  Result = (Left,Rest),
        ( Context = source(App,Clause,Seen)
        -> Next = source(App,Clause,(Seen,Prefix))
        ;  Next = Context ),
        receive_suffix(Mode, Tail, Rest, Kind, Next),
        loop_prefix(Kind, Mode, Context, Prefix, Left)
    ;   Mode = compile(_,_),
        receive_select(Mode, Body, Wait, _, 1, End, Cases, true),
        End > 1, Kind = tagged, Result = (Wait,Cases)
    ).

% Test identity only. A variable in the clause head or any prefix goal
% may already be bound, shared with the caller or constrained.
binding_entry(Head, Call, source(PIs,Clause,Seen), Form, _, Wait) :-
    term_variables(Head, Vars), Vars = [_|_],
    term_variables(Call, Next), term_variables(Seen, Earlier),
    member(X,Vars), same_variable(Next,X), \+ same_variable(Earlier,X), !,
    (   compound_slot(Clause, Call, Vars, Earlier, Seen),
        builtin_in_source(findall/3, PIs),
        builtin_in_source((==)/2, PIs), builtin_in_source((=)/2, PIs)
    ->  compound_wait(Head, Form, _, Wait)
    ;   Wait = actors:'$receive_binding'(Head,Form)
    ).
binding_entry(_, _, _, _, Entry, actors:Entry).

% The current clause can unpack a compound in this argument. This is
% only a placement hint. Never narrow the received pattern or alter
% the recursive call. Another clause might accept a different shape.
compound_slot(Clause, Call, Vars, Earlier, Seen) :-
    functor(Clause, _, N), between(1,N,I),
    arg(I, Clause, Pattern), compound(Pattern),
    arg(I, Call, X), var(X), same_variable(Vars,X),
    \+ same_variable(Earlier,X),
    term_variables(Pattern, Fields), scalar_fields(Fields, Seen), !.

% Retaining a nested heap term in the next frame can make inlining
% more expensive. Look for positive evidence that each field is used
% as a scalar. This is a cost heuristic only, never a run-time test.
scalar_fields([], _).
scalar_fields([X|Xs], Seen) :-
    scalar_use(Seen, X), scalar_fields(Xs, Seen).

% Seen is the left spine (clause head, first goal), second goal, ...
% Inspect only the preceding goals, without calling or binding them.
scalar_use((Earlier,Goal), X) :-
    (   nonvar(Goal), scalar_goal(Goal, X)
    ->  true
    ;   nonvar(Earlier), scalar_use(Earlier, X)
    ).

scalar_goal(_ is Expr, X) :-
    term_variables(Expr, Vars), same_variable(Vars,X).
scalar_goal(Test, X) :-
    functor(Test,F,1), memberchk(F,[atom,atomic,integer,float,number]),
    arg(1,Test,Y), X == Y.

% Collect in the calling frame. Returning a compound through a helper's
% output argument keeps its frame alive across the recursive call.
% Match and commit remain in actors:binding_read/1. Only a read that
% did not commit may fall back to the ordinary receiver.
compound_wait(Head, Form, Answers,
    ( sandbox_policy:'$receive_collect'(Head,Form)
    -> findall(Head, actors:binding_read(Head), Answers),
       ( Answers == [] -> actors:'$receive_pattern'(Head) ; Answers = [Head] )
    ;  actors:'$receive_pattern'(Head)
    )).

'$receive_collect'(Head, _) :-
    % Same collector limit as actors:'$receive_binding'/2.
    acyclic_term(Head), statistics(choices, Depth), Depth < 255.

original_entry(Mod:Entry, Entry) :- Mod == actors, nonvar(Entry).
original_entry(Wait, '$receive_binding'(Head,Form)) :-
    Wait = (If ; _), nonvar(If), If = (Gate -> Steps),
    nonvar(Gate), Gate = M:Marker, M == sandbox_policy,
    nonvar(Marker), Marker = '$receive_collect'(Head,Form),
    nonvar(Steps), Steps = (Find,_), nonvar(Find), Find = findall(_,_,Answers),
    var(Answers), compound_wait(Head, Form, Answers, Expected), Wait == Expected.

same_variable([Y|_], X) :- X == Y, !.
same_variable([_|Ys], X) :- same_variable(Ys, X).

% Only the outer conjunction of a direct loop can use this entry.
% Keep the original spelling, and never replace an application predicate.
loop_prefix(direct, compile(_,_), source(PIs,_,_), Goal, '$actor_loop_send'(Name,P,M)) :-
    nonvar(Goal), functor(Goal,Name,2), (Name == send ; Name == '!'),
    builtin_in_source(Name/2, PIs), !, arg(1,Goal,P), arg(2,Goal,M).
loop_prefix(direct, restore(_), _, Goal, Source) :-
    nonvar(Goal), Goal = '$actor_loop_send'(Name,P,M), (Name == send ; Name == '!'), !,
    Source =.. [Name,P,M].
loop_prefix(_, _, _, Goal, Goal).

builtin_in_source(PI, PIs) :-
    \+ memberchk(PI, PIs), isolation:shared_db_predicates(Shared),
    \+ memberchk(PI, Shared).

receive_select(Mode, Select, Result, T, I, K, D, Rest) :-
    nonvar(Select),
    (   Select = receive(Block)
    ->  Result = receive(Out),
        receive_block(Mode, Block, Out, T, I, K, D, Rest)
    ;   Select = receive(Block,Options), is_list(Options),
        Result = receive(Out,NewOptions),
        receive_block(Mode, Block, Out, T, I, J, D, Mid),
        receive_options(Mode, Options, NewOptions, T, J, K, Mid, Rest)
    ).

% The actor loader qualifies the block and the original branch calls
% between these two passes.
receive_block(Mode, Block, Out, T, I, J, D, Rest) :-
    nonvar(Block),
    (   Mode = restore(M)
    ->  Block = Module:Braces, Module == M, Out = M:{NewArms}
    ;   Block = Braces, Out = {NewArms}
    ),
    nonvar(Braces), Braces = {Arms},
    receive_arms(Mode, Arms, NewArms, T, I, J, D, Rest).

receive_arms(Mode, Arms, Result, T, I, K, D, Rest) :-
    nonvar(Arms),
    (   Arms = (Left;Right)
    ->  Result = (L;R),
        receive_arms(Mode, Left, L, T, I, J, D, Mid),
        receive_arms(Mode, Right, R, T, J, K, Mid, Rest)
    ;   Arms = (Head -> Goal), Result = (Head -> New),
        receive_branch(Mode, Goal, New, T, I, K, D, Rest)
    ).

receive_options(_, [], [], _, I, I, D, D).
receive_options(Mode, [O|Os], [N|Ns], T, I, K, D, Rest) :-
    nonvar(O),
    (   O = on_timeout(Goal)
    ->  N = on_timeout(New), receive_branch(Mode, Goal, New, T, I, J, D, Mid)
    ;   O = N, I = J, D = Mid
    ),
    receive_options(Mode, Os, Ns, T, J, K, Mid, Rest).

receive_branch(Mode, Goal, New, T, I, K, D, Rest) :-
    nonvar(Goal), Goal = (Prefix,Tail), !, New = (Prefix,Last),
    receive_branch(Mode, Tail, Last, T, I, K, D, Rest).
receive_branch(compile(F,A), Call, sandbox_policy:'$receive_tag'(T,I), T,I,J,
               (T == I -> Call ; Rest), Rest) :-
    nonvar(Call), functor(Call,F,A), !, J is I+1.
receive_branch(restore(M), Goal, M:Call, T,I,J, D, Rest) :-
    Goal == sandbox_policy:'$receive_tag'(T,I),
    nonvar(D), D = (Test -> Call ; Rest), Test == (T == I), !, J is I+1.
receive_branch(_, Goal, Goal, _, I, I, D, D).

'$receive_tag'(I,I).

safe_source_directive(dynamic(PI)) :- !, check_mutable_pi(PI).
safe_source_directive(discontiguous(PI)) :- !,
    forall(discontiguous_indicator(PI, _), true).
safe_source_directive(Directive) :-
    throw(error(permission_error(execute, sandboxed_directive, (:- Directive)),
                context(sandbox_policy:safe_source_directive/1,
                        'source directive is disabled in sandbox mode'))).

check_declared_pi((A,B)) :- !, check_declared_pi(A), check_declared_pi(B).
check_declared_pi(Name/Arity) :- atom(Name), integer(Arity), Arity >= 0, !.
check_declared_pi(PI) :-
    throw(error(type_error(predicate_indicator, PI),
                sandbox_policy:check_declared_pi/1)).

check_mutable_pi((A,B)) :- !, check_mutable_pi(A), check_mutable_pi(B).
check_mutable_pi(PI) :-
    check_declared_pi(PI),
    PI = Name/Arity,
    ( safe_source_head_pi(Name/Arity) -> true
    ; throw_sandbox(modify, PI, reserved_head)
    ).

check_clause_head(Head) :-
    ( var(Head) -> throw(error(instantiation_error, sandbox_policy:check_clause_head/1))
    ; Head = _:_ -> throw_sandbox(clause, Head, qualified_head)
    ; callable(Head), functor(Head, Name, Arity),
      safe_source_head_pi(Name/Arity) -> true
    ; throw_sandbox(clause, Head, reserved_head)
    ).

safe_source_head_pi(Name/_Arity) :- atom(Name), \+ sub_atom(Name, 0, 1, _, '$'),
    \+ reserved_source_name(Name).

reserved_source_name(statechart_spawn).
reserved_source_name(node_setting).
reserved_source_name(statechart_halt).
reserved_source_name(raise).
reserved_source_name(in).
reserved_source_name('$actor_load').
reserved_source_name('$actor_call').
reserved_source_name('$actor_cleanup').
reserved_source_name(module).
reserved_source_name(initialization).
reserved_source_name(term_expansion).
reserved_source_name(goal_expansion).
reserved_source_name(parallel).
reserved_source_name(first_solution).
reserved_source_name(server_spawn).
reserved_source_name(server_request).
reserved_source_name(server_promise).
reserved_source_name(server_yield).
reserved_source_name(server_upgrade).
reserved_source_name(server_halt).
reserved_source_name(server_stop).
reserved_source_name(supervisor_spawn).
reserved_source_name(supervisor_spawn_child).
reserved_source_name(supervisor_terminate_child).
reserved_source_name(supervisor_delete_child).
reserved_source_name(supervisor_respawn_child).
reserved_source_name(supervisor_which_children).
reserved_source_name(supervisor_count_children).
reserved_source_name(supervisor_halt).
reserved_source_name(supervisor_stop).
reserved_source_name(sandbox_call).
reserved_source_name(sandbox_library).
reserved_source_name(sandbox_library_call).
reserved_source_name(sandbox_spawn).
reserved_source_name(sandbox_supervisor_call).
reserved_source_name(sandbox_toplevel_call).
reserved_source_name(sandbox_toplevel_synch).
reserved_source_name(sandbox_yield).
reserved_source_name(sandbox_format).
reserved_source_name(sandbox_time).
reserved_source_name(sandbox_sleep).
reserved_source_name(sandbox_between).
reserved_source_name(sandbox_atom_string).
reserved_source_name(sandbox_random_member).
reserved_source_name(sandbox_builtin_call).
reserved_source_name(sandbox_clause).
reserved_source_name(sandbox_assert).
reserved_source_name(sandbox_asserta).
reserved_source_name(sandbox_assertz).
reserved_source_name(sandbox_retract).
reserved_source_name(sandbox_retractall).
reserved_source_name(sandbox_abolish).

check_spawn_options([]).
check_spawn_options([node(Node)|Options]) :-
    allowed_spawn_node_url(Node),
    !,
    check_spawn_options(Options).
check_spawn_options([node(Node)|_]) :- !,
    throw(error(permission_error(option, sandboxed, node(Node)),
                context(sandbox_policy:sandbox_prepare_spawn/7,
                        'remote spawn destination is not allowlisted'))).
check_spawn_options([_|Options]) :- check_spawn_options(Options).

allowed_spawn_node_url(Node) :- loopback_node_url(Node), !.
allowed_spawn_node_url(Node) :- source_origin_allowed(Node).

loopback_node_url(Node0) :-
    source_policy:uri_atom(Node0, Node),
    member(Prefix, ['http://127.0.0.1:', 'https://127.0.0.1:',
                    'ws://127.0.0.1:', 'wss://127.0.0.1:',
                    'http://localhost:', 'https://localhost:',
                    'ws://localhost:', 'wss://localhost:']),
    atom_concat(Prefix, _, Node),
    !.


                 /*******************************
                 *        RUNTIME REWRITE        *
                 *******************************/

rewrite_goal(Mode, Profile, Module, AppPIs, Goal0, Goal) :-
    rewrite_goal_(Mode, Profile, Module, AppPIs, Goal0, Goal), !.
rewrite_goal(_, _, _, _, Goal, Goal).

rewrite_goal_(M,P,C,A,Goal,sandbox_policy:sandbox_library(M,P,C,A,Goal)) :-
    isolation:library_callback(Goal,_,_), !.
rewrite_goal_(Mode, Profile, Module, AppPIs, Var,
              sandbox_policy:sandbox_call(Mode,Profile,Module,AppPIs,Var)) :- var(Var).
% Options can be computed at runtime; check and prepare callback goals then,
% using the same policy/context path as receive and synchronous waits.
rewrite_goal_(M,P,C,A,yield(R,Answer,Options),
              sandbox_policy:sandbox_yield(M,P,C,A,R,Answer,Options)) :- !.
rewrite_goal_(_,_,_,_,statechart_halt(P,R),statechart_actor:statechart_halt(P,R)) :- !.
rewrite_goal_(_,_,_,_,statechart_halt(P,R,T),statechart_actor:statechart_halt(P,R,T)) :- !.
rewrite_goal_(_,_,_,_,raise(E),statechart_actor:raise(E)) :- !.
rewrite_goal_(_,_,_,_,in(S),statechart_actor:in(S)) :- !.
rewrite_goal_(M,P,C,_A,statechart_spawn(Pid,Options),
              statechart_actor:statechart_spawn_in(M,P,C,Pid,Options)) :- !.
% Match the SWI actor I/O prelude without requiring Trealla to redefine a
% built-in predicate. Stream-specific write/2, writeln/2 and nl/1 remain forbidden.
rewrite_goal_(_M,_P,_C,_A,write(Term),
              actors:terminal_output(Term,[source(io)])).
rewrite_goal_(_M,_P,_C,_A,writeln(Term),
              actors:terminal_output(Term,[source(io_line)])).
rewrite_goal_(_M,_P,_C,_A,nl,
              sandbox_policy:sandbox_format('~n',[])).
% The SWI actor I/O prelude redefines the non-stream format predicates.  A
% private Trealla source module cannot redefine built-ins, so route those two
% forms through an explicitly imported sandbox helper instead.  format/3 is
% deliberately left as forbidden stream I/O.
rewrite_goal_(_M,_P,_C,_A,format(Format),
              sandbox_policy:sandbox_format(Format,[])).
rewrite_goal_(_M,_P,_C,_A,format(Format,Args),
              sandbox_policy:sandbox_format(Format,Args)).
% Trealla's native time/1 writes its report to the process stream.  On a Web
% Prolog node that leaks into the container log, so report wall and CPU time
% through the actor's inherited terminal while retaining time/1's meta-call
% and backtracking behaviour.
rewrite_goal_(M,P,C,A,time(Goal0),
              sandbox_policy:sandbox_time(C,Goal)) :-
    rewrite_goal(M,P,C,A,Goal0,Goal).
% random_member/2 is provided by SWI's library(random), which is part of the
% demonstrator's normal environment, but Trealla v3.13.4 has no equivalent.
rewrite_goal_(_M,_P,_C,_A,random_member(Element,List),
              sandbox_policy:sandbox_random_member(Element,List)).
% sleep/1 is available in Trealla's user module but is not inherited by the
% short-lived private modules used for actor sessions.
rewrite_goal_(_M,_P,_C,_A,sleep(Seconds),
              sandbox_policy:sandbox_sleep(Seconds)).
% SWI accepts `infinite` (and its `inf` alias) as the upper bound of
% between/3.  Trealla currently requires an integer, so keep portable actor
% programs on SWI's public contract through this small compatibility bridge.
rewrite_goal_(_M,_P,_C,_A,between(Low,High,Value),
              sandbox_policy:sandbox_between(Low,High,Value)).
% Trealla represents strings as character lists but does not provide SWI's
% atom_string/2 compatibility predicate.  Route it through atom_chars/2 so
% shared tutorial and application source retains the SWI spelling.
rewrite_goal_(_M,_P,_C,_A,atom_string(Atom,String),
              sandbox_policy:sandbox_atom_string(Atom,String)).
% Session input is an actor protocol operation, never a read from the node's
% process-local standard input.  This matches SWI's isotope goal rewrite.
rewrite_goal_(_M,_P,_C,_A,read(Term),actors:input('|:',Term)).
rewrite_goal_(M,P,C,A,clause(Head,Body),
              sandbox_policy:sandbox_clause(M,P,C,A,Head,Body)).
rewrite_goal_(M,P,C,A,(X0,Y0),(X,Y)) :- rewrite_goal(M,P,C,A,X0,X), rewrite_goal(M,P,C,A,Y0,Y).
rewrite_goal_(M,P,C,A,(X0;Y0),(X;Y)) :- rewrite_goal(M,P,C,A,X0,X), rewrite_goal(M,P,C,A,Y0,Y).
rewrite_goal_(M,P,C,A,(X0->Y0),(X->Y)) :- rewrite_goal(M,P,C,A,X0,X), rewrite_goal(M,P,C,A,Y0,Y).
rewrite_goal_(M,P,C,A,(\+X0),(\+X)) :- rewrite_goal(M,P,C,A,X0,X).
rewrite_goal_(M,P,C,A,receive(Q0),receive(Q)) :- rewrite_receive(M,P,C,A,Q0,Q).
rewrite_goal_(M,P,C,A,receive(Q0,O0),receive(Q,O)) :- rewrite_receive(M,P,C,A,Q0,Q), rewrite_receive_options(M,P,C,A,O0,O).
rewrite_goal_(M,P,C,A,spawn(X),sandbox_policy:sandbox_spawn(M,P,C,A,X,_,[])).
rewrite_goal_(M,P,C,A,spawn(X,Pid),sandbox_policy:sandbox_spawn(M,P,C,A,X,Pid,[])).
rewrite_goal_(M,P,C,A,spawn(X,Pid,O),sandbox_policy:sandbox_spawn(M,P,C,A,X,Pid,O)).
% Every creation predicate that accepts src_* options must pass its source
% through the source policy, exactly as spawn/1-3 does.
rewrite_goal_(M,P,C,A,toplevel_spawn(Pid),sandbox_policy:sandbox_toplevel_spawn(M,P,C,A,Pid,[])).
rewrite_goal_(M,P,C,A,toplevel_spawn(Pid,O),sandbox_policy:sandbox_toplevel_spawn(M,P,C,A,Pid,O)).
rewrite_goal_(M,P,C,A,server_spawn(CB,S,Pid),sandbox_policy:sandbox_server_spawn(M,P,C,A,CB,S,Pid,[])).
rewrite_goal_(M,P,C,A,server_spawn(CB,S,Pid,O),sandbox_policy:sandbox_server_spawn(M,P,C,A,CB,S,Pid,O)).
rewrite_goal_(M,P,C,A,server_upgrade(To,CB,O),sandbox_policy:sandbox_server_upgrade(M,P,C,A,To,CB,O)).
% Recheck runtime-bound child data before dispatch. Static inspection may
% deliberately leave opaque specifications untouched in blacklist mode.
rewrite_goal_(M,P,C,A,supervisor_spawn(Specs,Pid),
              sandbox_policy:sandbox_supervisor_call(M,P,C,A,supervisor_spawn(Specs,Pid))).
rewrite_goal_(M,P,C,A,supervisor_spawn(Specs,Pid,Options),
              sandbox_policy:sandbox_supervisor_call(M,P,C,A,supervisor_spawn(Specs,Pid,Options))).
rewrite_goal_(M,P,C,A,supervisor_spawn_child(Sup,Spec,Reply),
              sandbox_policy:sandbox_supervisor_call(M,P,C,A,supervisor_spawn_child(Sup,Spec,Reply))).
rewrite_goal_(M,P,C,A,toplevel_call_synch(Pid,X,R),sandbox_policy:sandbox_toplevel_synch(M,P,C,A,call,Pid,X,R,[])).
rewrite_goal_(M,P,C,A,toplevel_call_synch(Pid,X,R,O),sandbox_policy:sandbox_toplevel_synch(M,P,C,A,call,Pid,X,R,O)).
rewrite_goal_(M,P,C,A,toplevel_next_synch(Pid,R),sandbox_policy:sandbox_toplevel_synch(M,P,C,A,next,Pid,true,R,[])).
rewrite_goal_(M,P,C,A,toplevel_next_synch(Pid,R,O),sandbox_policy:sandbox_toplevel_synch(M,P,C,A,next,Pid,true,R,O)).
rewrite_goal_(M,P,C,A,toplevel_call(Pid,X),sandbox_policy:sandbox_toplevel_call(M,P,C,A,Pid,X,[])).
rewrite_goal_(M,P,C,A,toplevel_call(Pid,X,O),sandbox_policy:sandbox_toplevel_call(M,P,C,A,Pid,X,O)).
rewrite_goal_(M,P,C,A,once(X0),once(X)) :- rewrite_goal(M,P,C,A,X0,X).
rewrite_goal_(M,P,C,A,ignore(X0),ignore(X)) :- rewrite_goal(M,P,C,A,X0,X).
rewrite_goal_(M,P,C,A,catch(X0,E,H0),
              sandbox_policy:sandbox_control_catch(C,X,E,H)) :-
    rewrite_goal(M,P,C,A,X0,X), rewrite_goal(M,P,C,A,H0,H).
rewrite_goal_(M,P,C,A,setup_call_cleanup(S0,X0,K0),setup_call_cleanup(S,X,K)) :- rewrite_goal(M,P,C,A,S0,S), rewrite_goal(M,P,C,A,X0,X), rewrite_goal(M,P,C,A,K0,K).
rewrite_goal_(M,P,C,A,call_cleanup(X0,K0),call_cleanup(X,K)) :- rewrite_goal(M,P,C,A,X0,X), rewrite_goal(M,P,C,A,K0,K).
rewrite_goal_(M,P,C,A,forall(X0,Y0),forall(X,Y)) :- rewrite_goal(M,P,C,A,X0,X), rewrite_goal(M,P,C,A,Y0,Y).
rewrite_goal_(M,P,C,A,findall(T,X0,B),findall(T,X,B)) :- rewrite_goal(M,P,C,A,X0,X).
rewrite_goal_(M,P,C,A,findnsols(N,T,X0,B),findnsols(N,T,X,B)) :- rewrite_goal(M,P,C,A,X0,X).
rewrite_goal_(M,P,C,A,bagof(T,X0,B),bagof(T,X,B)) :- rewrite_goal(M,P,C,A,X0,X).
rewrite_goal_(M,P,C,A,setof(T,X0,B),setof(T,X,B)) :- rewrite_goal(M,P,C,A,X0,X).
rewrite_goal_(M,P,C,A,call(X),sandbox_policy:sandbox_call(M,P,C,A,X)).
rewrite_goal_(M,P,C,A,call(X,B),sandbox_policy:sandbox_call(M,P,C,A,X,B)).
rewrite_goal_(M,P,C,A,call(X,B,D),sandbox_policy:sandbox_call(M,P,C,A,X,B,D)).
rewrite_goal_(M,P,C,A,call(X,B,D,E),sandbox_policy:sandbox_call(M,P,C,A,X,B,D,E)).
rewrite_goal_(M,P,C,A,call(X,B,D,E,F),sandbox_policy:sandbox_call(M,P,C,A,X,B,D,E,F)).
rewrite_goal_(M,P,C,A,call(X,B,D,E,F,G),sandbox_policy:sandbox_call(M,P,C,A,X,B,D,E,F,G)).
rewrite_goal_(M,P,C,A,call(X,B,D,E,F,G,H),sandbox_policy:sandbox_call(M,P,C,A,X,B,D,E,F,G,H)).
rewrite_goal_(M,P,C,A,call(X,B,D,E,F,G,H,I),sandbox_policy:sandbox_call(M,P,C,A,X,B,D,E,F,G,H,I)).
rewrite_goal_(M,P,C,A,assert(X),sandbox_policy:sandbox_assert(M,P,C,A,X)).
rewrite_goal_(M,P,C,A,assert(X,R),sandbox_policy:sandbox_assert(M,P,C,A,X,R)).
rewrite_goal_(M,P,C,A,asserta(X),sandbox_policy:sandbox_asserta(M,P,C,A,X)).
rewrite_goal_(M,P,C,A,asserta(X,R),sandbox_policy:sandbox_asserta(M,P,C,A,X,R)).
rewrite_goal_(M,P,C,A,assertz(X),sandbox_policy:sandbox_assertz(M,P,C,A,X)).
rewrite_goal_(M,P,C,A,assertz(X,R),sandbox_policy:sandbox_assertz(M,P,C,A,X,R)).
rewrite_goal_(M,P,C,A,retract(X),sandbox_policy:sandbox_retract(M,P,C,A,X)).
rewrite_goal_(M,P,C,A,retractall(X),sandbox_policy:sandbox_retractall(M,P,C,A,X)).
rewrite_goal_(M,P,C,A,abolish(X),sandbox_policy:sandbox_abolish(M,P,C,A,X)).
rewrite_goal_(M,P,C,A,abolish(N,R),sandbox_policy:sandbox_abolish(M,P,C,A,N,R)).

rewrite_receive(M,P,C,A,{Q0},{Q}) :- !, rewrite_receive_clauses(M,P,C,A,Q0,Q).
rewrite_receive(M,P,C,A,Q0,Q) :- rewrite_receive_clauses(M,P,C,A,Q0,Q).

rewrite_receive_clauses(M,P,C,A,(X0;Y0),(X;Y)) :- !,
    rewrite_receive_clauses(M,P,C,A,X0,X), rewrite_receive_clauses(M,P,C,A,Y0,Y).
rewrite_receive_clauses(M,P,C,A,(H0->B0),(H->B)) :- !,
    rewrite_receive_head(M,P,C,A,H0,H), rewrite_goal(M,P,C,A,B0,B).
rewrite_receive_clauses(_,_,_,_,Q,Q).

rewrite_receive_head(M,P,C,A,H0,H) :-
    nonvar(H0), H0 = if(Pattern,G0), !,
    H = if(Pattern,G),
    rewrite_goal(M,P,C,A,G0,G).
rewrite_receive_head(_,_,_,_,H,H).

rewrite_receive_options(_,_,_,_,Options,Options) :- var(Options), !.
rewrite_receive_options(M,P,C,A,Options0,Options) :-
    ( is_list(Options0) -> rewrite_receive_option_list(M,P,C,A,Options0,Options)
    ; Options = Options0 ).
rewrite_receive_option_list(_,_,_,_,[],[]).
rewrite_receive_option_list(M,P,C,A,[on_timeout(G0)|Os0],[on_timeout(G)|Os]) :- !,
    rewrite_goal(M,P,C,A,G0,G), rewrite_receive_option_list(M,P,C,A,Os0,Os).
rewrite_receive_option_list(M,P,C,A,[O|Os0],[O|Os]) :- rewrite_receive_option_list(M,P,C,A,Os0,Os).

sandbox_library(M,P,C,A,forall(Generate,Test)) :- !,
    \+ (sandbox_library_call(M,P,C,A,Generate),
        \+ sandbox_library_call(M,P,C,A,Test)).
sandbox_library(M,P,C,A,Goal0) :-
    isolation:check_library_index(Goal0),
    isolation:library_callback(Goal0,Closure,_), Goal0 =.. [Name,_|Args],
    Guard = sandbox_policy:sandbox_library_call(M,P,C,A,Closure),
    Goal =.. [Name,Guard|Args], call(Goal).
sandbox_library_call(M,P,C,A,Closure) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[]).
sandbox_library_call(M,P,C,A,Closure,A1) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[A1]).
sandbox_library_call(M,P,C,A,Closure,A1,A2) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[A1,A2]).
sandbox_library_call(M,P,C,A,Closure,A1,A2,A3) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[A1,A2,A3]).
sandbox_library_call(M,P,C,A,Closure,A1,A2,A3,A4) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[A1,A2,A3,A4]).
sandbox_library_call(M,P,C,A,Closure,A1,A2,A3,A4,A5) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[A1,A2,A3,A4,A5]).
sandbox_library_call(M,P,C,A,Closure,A1,A2,A3,A4,A5,A6) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[A1,A2,A3,A4,A5,A6]).
sandbox_library_call(M,P,C,A,Closure,A1,A2,A3,A4,A5,A6,A7) :-
    isolation:library_callable(Closure), guarded_call(M,P,C,A,Closure,[A1,A2,A3,A4,A5,A6,A7]).

sandbox_call(Mode,Profile,Module,AppPIs,Closure) :-
    guarded_call(Mode,Profile,Module,AppPIs,Closure,[]).
sandbox_call(M,P,C,A,X,B) :- guarded_call(M,P,C,A,X,[B]).
sandbox_call(M,P,C,A,X,B,D) :- guarded_call(M,P,C,A,X,[B,D]).
sandbox_call(M,P,C,A,X,B,D,E) :- guarded_call(M,P,C,A,X,[B,D,E]).
sandbox_call(M,P,C,A,X,B,D,E,F) :- guarded_call(M,P,C,A,X,[B,D,E,F]).
sandbox_call(M,P,C,A,X,B,D,E,F,G) :- guarded_call(M,P,C,A,X,[B,D,E,F,G]).
sandbox_call(M,P,C,A,X,B,D,E,F,G,H) :- guarded_call(M,P,C,A,X,[B,D,E,F,G,H]).
sandbox_call(M,P,C,A,X,B,D,E,F,G,H,I) :- guarded_call(M,P,C,A,X,[B,D,E,F,G,H,I]).

guarded_call(Mode, Profile, Module, AppPIs, Closure, Extra) :-
    must_be(callable, Closure),
    completed_call_goal(Closure,Extra,Goal0),
    profile_check_goal(Profile,Goal0),
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal0),
    rewrite_goal(Mode, Profile, Module, AppPIs, Goal0, Goal),
    call_guarded_context(Module, Goal).

call_guarded_context(actor_context, Goal) :- !,
    context_module(actor_context,RuntimeModule), isolation:run_actor_query(RuntimeModule,Goal).
call_guarded_context(Module,Goal) :- call_in_context(Module,Goal).

%!  sandbox_control_catch(+Module, :Goal, ?Catcher, :Recover) is nondet.
%
%   ISO catch/3 for application exceptions, while runtime controls remain
%   reserved to the actor and PTCP boundaries.  Test the control term before
%   unifying Catcher so a catch-all cannot consume it.

sandbox_control_catch(Module, Goal, Catcher, Recover) :-
    catch(call_in_context(Module, Goal), Error,
          sandbox_recover(Module, Error, Catcher, Recover)).

sandbox_recover(_, Error, _, _) :-
    reserved_runtime_control(Error),
    !,
    throw(Error).
sandbox_recover(Module, Error, Catcher, Recover) :-
    ( Error = Catcher -> call_in_context(Module, Recover) ; throw(Error) ).

reserved_runtime_control(actor_exit).
reserved_runtime_control('$abort_goal').
reserved_runtime_control('$resource_idle').
reserved_runtime_control(time_limit_exceeded).
reserved_runtime_control(error(time_limit_exceeded(_, _), _)).

sandbox_assert(M,P,C,A,Clause) :- guarded_assert(assertz,M,P,C,A,Clause).
sandbox_assert(M,P,C,A,Clause,Ref) :- guarded_assert_ref(assertz,M,P,C,A,Clause,Ref).
sandbox_asserta(M,P,C,A,Clause) :- guarded_assert(asserta,M,P,C,A,Clause).
sandbox_asserta(M,P,C,A,Clause,Ref) :- guarded_assert_ref(asserta,M,P,C,A,Clause,Ref).
sandbox_assertz(M,P,C,A,Clause) :- guarded_assert(assertz,M,P,C,A,Clause).
sandbox_assertz(M,P,C,A,Clause,Ref) :- guarded_assert_ref(assertz,M,P,C,A,Clause,Ref).

sandbox_retract(_Mode, _Profile, Module, _AppPIs, Head) :-
    check_clause_head(Head), context_module(Module, RuntimeModule),
    changing(RuntimeModule), call(RuntimeModule:retract(Head)).

sandbox_retractall(_Mode, _Profile, Module, _AppPIs, Head) :-
    check_clause_head(Head), context_module(Module, RuntimeModule),
    changing(RuntimeModule), call(RuntimeModule:retractall(Head)).

sandbox_abolish(_Mode, _Profile, Module, _AppPIs, PI) :-
    check_mutable_pi(PI), context_module(Module, RuntimeModule),
    changing(RuntimeModule), call(RuntimeModule:abolish(PI)).

% Trealla's native abolish/2 takes an option list, unlike the ISO/SWI
% Name,Arity form exposed by the Web Prolog profile. Normalize that portable
% form to abolish/1 so it cannot escape the actor's private module.
sandbox_abolish(_Mode, _Profile, Module, _AppPIs, Name, Arity) :-
    check_mutable_pi(Name/Arity), context_module(Module, RuntimeModule),
    changing(RuntimeModule), call(RuntimeModule:abolish(Name/Arity)).

sandbox_supervisor_call(Mode,Profile,Module,AppPIs,Goal) :-
    profile_check_goal(Profile,Goal),
    sandbox_check_goal_(Mode,Profile,Module,AppPIs,Goal),
    call_in_context(Module,Goal).

sandbox_spawn(Mode, Profile, Module, _AppPIs, Goal0, Pid, Options0) :-
    actors:validate_spawn_options(Options0,public),
    context_module(Module, RuntimeModule),
    % Nested src_predicates/1 is resolved only at runtime, after the parent
    % session's submitted source has been installed in its private module.
    % Materialize it here before the public-source validator sees the option.
    isolation:rewrite_source_options(Options0, RuntimeModule, Options1),
    sandbox_prepare_spawn(Mode, Profile, Module, Goal0, Options1,
                          Goal, Options),
    actors:spawn(Goal, Pid, Options),
    !.

% toplevel_spawn/1-2, server_spawn/3-4 and server_upgrade/3 previously reached
% their runtime implementations unrewritten, so source supplied through them
% skipped safe_source_directive/1 and clause-body rewriting altogether.
sandbox_toplevel_spawn(Mode, Profile, Module, _AppPIs, Pid, Options0) :-
    toplevel_actors:validate_toplevel_spawn_options(Options0, public),
    sandbox_creation_source(Mode, Profile, Module, Options0, Options),
    context_module(Module, RuntimeModule),
    toplevel_actors:toplevel_spawn(Pid, RuntimeModule:Options),
    !.

sandbox_server_spawn(Mode, Profile, Module, _AppPIs, Callback, State, Pid, Options0) :-
    must_be(list, Options0),
    sandbox_creation_source(Mode, Profile, Module, Options0, Options),
    context_module(Module, RuntimeModule),
    server_actor:server_spawn(RuntimeModule:Callback, State, Pid, Options),
    !.

sandbox_server_upgrade(Mode, Profile, Module, _AppPIs, To, Callback, Options0) :-
    must_be(list, Options0),
    sandbox_creation_source(Mode, Profile, Module, Options0, Options),
    context_module(Module, RuntimeModule),
    server_actor:server_upgrade(To, RuntimeModule:Callback, Options),
    !.

% Validate and lower creation source like sandbox_prepare_spawn/7. A remote
% creation is validated here but sent unlowered: the receiving node applies
% its own policy, and Trealla's private helpers are not portable wire goals.
sandbox_creation_source(Mode0, Profile, Module, Options0, Options) :-
    normalize_sandbox_mode(Mode0, Mode),
    (   Mode == off
    ->  Options = Options0
    ;   context_module(Module, RuntimeModule),
        isolation:rewrite_source_options(Options0, RuntimeModule, Options1),
        resolve_source_options(Options1, Resolved),
        check_source_options_size(Resolved),
        prepare_source_options(Mode, Profile, Resolved, Local, _),
        (   memberchk(node(Node0), Resolved),
            source_policy:uri_atom(Node0, Node), Node \== localhost
        ->  Options = Resolved
        ;   Options = Local
        )
    ).

% Runtime checks cover computed callbacks/options as well as the query goal.
sandbox_yield(Mode,Profile,Module,AppPIs,Reference,Answer,Options0) :-
    must_be(integer,Reference),
    strip_module(Options0,Explicit,RawOptions),
    rpc:validate_client_options(yield,RawOptions),
    check_receive_options(Mode,Profile,Module,AppPIs,RawOptions),
    forall(member(on_timeout(Callback),RawOptions),profile_check_goal(Profile,Callback)),
    rewrite_receive_options(Mode,Profile,Module,AppPIs,RawOptions,Options),
    (nonvar(Explicit) -> Caller=Explicit ; context_module(Module,Caller)),
    !,
    rpc:yield(Reference,Answer,Caller:Options).

sandbox_toplevel_synch(Mode,Profile,Module,AppPIs,Kind,Pid,Goal0,Answer,Options0) :-
    context_module(Module,RuntimeModule),
    toplevel_actors:synchronous_options(Kind,RuntimeModule:Options0,_,_,_),
    toplevel_actors:synchronous_pid(Pid,ResolvedPid),
    profile_check_goal(Profile,Goal0),
    sandbox_check_goal_(Mode,Profile,Module,AppPIs,Goal0),
    check_receive_options(Mode,Profile,Module,AppPIs,Options0),
    forall(member(on_timeout(Callback),Options0),profile_check_goal(Profile,Callback)),
    rewrite_receive_options(Mode,Profile,Module,AppPIs,Options0,Options1),
    % Keep the public default template independent of the execution guard.
    % Otherwise the local call/1 protection becomes visible in answer rows.
    (Kind==call, \+memberchk(template(_),Options1) ->
        strip_module(Goal0,_,Template),Options=[template(Template)|Options1]
    ; Options=Options1),
    (toplevel_actors:remote_toplevel_route(ResolvedPid,_) -> Goal=Goal0
    ; rewrite_goal(Mode,Profile,Module,AppPIs,Goal0,Prepared),
      % The wrapper strips outer caller qualification. Nest prepared helpers
      % under call/1 so their execution modules survive that boundary.
      Goal=call(Prepared)),
    % Preparation has one result. Do not retain its alternatives across a
    % synchronous request, or revisit them when output unification fails.
    !,
    (Kind==call -> toplevel_actors:toplevel_call_synch(ResolvedPid,Goal,Answer,RuntimeModule:Options)
    ; toplevel_actors:toplevel_next_synch(ResolvedPid,Answer,RuntimeModule:Options)).

sandbox_toplevel_call(Mode, Profile, Module, AppPIs, Pid, Goal0, Options) :-
    profile_check_goal(Profile, Goal0),
    sandbox_check_goal_(Mode, Profile, Module, AppPIs, Goal0),
    ( nonvar(Pid), compound(Pid), functor(Pid,@,2),
      current_predicate(distribution:remote_pid_writer/3),
      distribution:remote_pid_writer(Pid,_,_)
    -> Goal=Goal0 % The peer executes portable Prolog, not our private guards.
    ; rewrite_goal(Mode, Profile, Module, AppPIs, Goal0, Goal)
    ),
    toplevel_actors:toplevel_call(Pid, Goal, Options).

guarded_assert(Operation, Mode, Profile, Module, AppPIs, Clause0) :-
    check_asserted_clause_head(Clause0),
    ( Clause0 = (Head :- Body0)
    -> profile_check_goal(Profile, Body0),
       sandbox_check_goal_(Mode, Profile, Module, AppPIs, Body0),
       rewrite_goal(Mode, Profile, Module, AppPIs, Body0, Body), Clause = (Head :- Body)
    ; Clause = Clause0
    ),
    context_module(Module, RuntimeModule),
    changing(RuntimeModule), Goal =.. [Operation, Clause], call(RuntimeModule:Goal).

guarded_assert_ref(Operation, Mode, Profile, Module, AppPIs, Clause0, Ref) :-
    check_asserted_clause_head(Clause0),
    ( Clause0 = (Head :- Body0)
    -> profile_check_goal(Profile, Body0),
       sandbox_check_goal_(Mode, Profile, Module, AppPIs, Body0),
       rewrite_goal(Mode, Profile, Module, AppPIs, Body0, Body), Clause = (Head :- Body)
    ; Clause = Clause0
    ),
    context_module(Module, RuntimeModule),
    changing(RuntimeModule), Goal =.. [Operation, Clause, Ref], call(RuntimeModule:Goal).

% HTTP client/control resolution must not move database guards into node.
call_in_context(http_context, Goal) :- !, node:run_http_query(Goal).
call_in_context(Module, Goal) :- context_module(Module, RuntimeModule), call(RuntimeModule:Goal).

context_module(http_context, user) :- !.
context_module(actor_context, Module) :- !,
    actors:self(Pid),
    ( isolation:actor_source_module(Pid, Module) -> true
    ; isolation:actor_module(Pid, Module) -> true
    ; throw(error(existence_error(actor_context, source_module), sandbox_policy))
    ).
context_module(Module, Module).


                 /*******************************
                 *       DENY/ALLOW TABLES       *
                 *******************************/

throw_sandbox(Action, Subject, Category) :-
    throw(error(permission_error(Action, sandboxed, Subject),
                context(sandbox_policy:sandbox_check_goal/4, Category))).

forbidden_goal(Goal, Category) :- callable(Goal), functor(Goal,N,A), forbidden_pi(N/A,Category).

forbidden_pi('$actor_unpack'/1,private_helper).
forbidden_pi('$actor_loop_send'/3,private_helper).
forbidden_pi('$ws_open'/4,stream_io).
forbidden_pi('$ws_read'/4,stream_io).
forbidden_pi('$wp_ws_read'/5,stream_io).
forbidden_pi('$ws_write'/4,stream_io).
forbidden_pi('$ws_linger'/2,stream_io).
forbidden_pi('$ws_state'/5,stream_io).
forbidden_pi(open/3,stream_io). forbidden_pi(open/4,stream_io).
forbidden_pi(close/1,stream_io). forbidden_pi(close/2,stream_io).
forbidden_pi(current_input/1,stream_io). forbidden_pi(current_output/1,stream_io).
forbidden_pi(set_input/1,stream_io). forbidden_pi(set_output/1,stream_io).
forbidden_pi(get_byte/1,stream_io). forbidden_pi(get_byte/2,stream_io).
forbidden_pi(get_char/1,stream_io). forbidden_pi(get_char/2,stream_io).
forbidden_pi(get_code/1,stream_io). forbidden_pi(get_code/2,stream_io).
forbidden_pi(put_byte/1,stream_io). forbidden_pi(put_byte/2,stream_io).
forbidden_pi(put_char/1,stream_io). forbidden_pi(put_char/2,stream_io).
forbidden_pi(put_code/1,stream_io). forbidden_pi(put_code/2,stream_io).
forbidden_pi(read/1,stream_io). forbidden_pi(read/2,stream_io).
forbidden_pi(read_term/2,stream_io). forbidden_pi(read_term/3,stream_io).
forbidden_pi(write/2,stream_io).
forbidden_pi(writeln/2,stream_io).
forbidden_pi(writeq/1,stream_io). forbidden_pi(writeq/2,stream_io).
forbidden_pi(write_term/2,stream_io). forbidden_pi(write_term/3,stream_io).
forbidden_pi(format/3,stream_io).
forbidden_pi(nl/1,stream_io).
forbidden_pi(consult/1,module_loading). forbidden_pi(reconsult/1,module_loading).
forbidden_pi((ensure_loaded)/1,module_loading). forbidden_pi(load_files/1,module_loading).
forbidden_pi(load_files/2,module_loading). forbidden_pi((use_module)/1,module_loading).
forbidden_pi((use_module)/2,module_loading). forbidden_pi(unload_file/1,module_loading).
forbidden_pi(halt/0,runtime_state). forbidden_pi(halt/1,runtime_state).
forbidden_pi(shell/1,process_execution). forbidden_pi(shell/2,process_execution).
forbidden_pi(system/1,process_execution). forbidden_pi(process_create/2,process_execution).
forbidden_pi(process_create/3,process_execution). forbidden_pi(process_kill/1,process_execution).
forbidden_pi(delete_file/1,filesystem). forbidden_pi(rename_file/2,filesystem).
forbidden_pi(make_directory/1,filesystem). forbidden_pi(delete_directory/1,filesystem).
forbidden_pi(directory_files/2,filesystem). forbidden_pi(working_directory/2,filesystem).
forbidden_pi(exists_file/1,filesystem). forbidden_pi(exists_directory/1,filesystem).
forbidden_pi(access_file/2,filesystem). forbidden_pi(read_file_to_string/3,filesystem).
forbidden_pi(getenv/2,environment). forbidden_pi(setenv/2,environment). forbidden_pi(unsetenv/1,environment).
forbidden_pi(socket_client_open/3,network). forbidden_pi(socket_server_open/3,network).
forbidden_pi(http_open/3,network). forbidden_pi(http_get/3,network). forbidden_pi(http_post/4,network).
forbidden_pi(load_foreign_library/1,foreign_code). forbidden_pi(load_foreign_library/2,foreign_code).
forbidden_pi(thread_create/3,threads). forbidden_pi(thread_send_message/2,threads).
forbidden_pi(thread_get_message/1,threads). forbidden_pi(thread_get_message/2,threads).
forbidden_pi(thread_get_message/3,threads). forbidden_pi(thread_signal/2,threads).
forbidden_pi(message_queue_create/1,threads). forbidden_pi(message_queue_create/2,threads).
forbidden_pi(message_queue_destroy/1,threads). forbidden_pi(mutex_create/2,threads).
forbidden_pi(mutex_lock/1,threads). forbidden_pi(mutex_unlock/1,threads).
forbidden_pi(with_mutex/2,threads). forbidden_pi(bb_put/2,runtime_state).
forbidden_pi(bb_get/2,runtime_reflection). forbidden_pi(bb_delete/1,runtime_state).
forbidden_pi(nb_setval/2,runtime_state). forbidden_pi(nb_getval/2,runtime_reflection).
forbidden_pi(nb_current/2,runtime_reflection). forbidden_pi(nb_delete/1,runtime_state).
forbidden_pi(current_predicate/1,runtime_reflection). forbidden_pi(predicate_property/2,runtime_reflection).
forbidden_pi(current_prolog_flag/2,runtime_reflection). forbidden_pi(set_prolog_flag/2,runtime_state).
forbidden_pi(op/3,parser_state). forbidden_pi(char_conversion/2,parser_state).
forbidden_pi(clause/2,runtime_reflection). forbidden_pi(listing/0,runtime_reflection).
forbidden_pi(listing/1,runtime_reflection).

whitelist_goal(_Module, AppPIs, Goal) :-
    functor(Goal,N,A), (memberchk(N/A,AppPIs); actor_safe_pi(N/A)), !.
whitelist_goal(Module, _AppPIs, Goal) :-
    catch(sandbox:safe_goal(Module:Goal), _, fail), !.
whitelist_goal(_Module, _AppPIs, Goal) :-
    functor(Goal,N,A), safe_pi(N/A).

safe_pi(true/0). safe_pi(fail/0). safe_pi(repeat/0). safe_pi(!/0).
safe_pi((=)/2). safe_pi((\=)/2). safe_pi((==)/2). safe_pi((\==)/2).
safe_pi((@<)/2). safe_pi((@=<)/2). safe_pi((@>)/2). safe_pi((@>=)/2).
safe_pi(compare/3). safe_pi(var/1). safe_pi(nonvar/1). safe_pi(atom/1).
safe_pi(integer/1). safe_pi(float/1). safe_pi(number/1). safe_pi(atomic/1).
safe_pi(compound/1). safe_pi(callable/1). safe_pi(ground/1). safe_pi(acyclic_term/1).
safe_pi(functor/3). safe_pi(arg/3). safe_pi((=..)/2). safe_pi(copy_term/2).
safe_pi(numbervars/3). safe_pi(term_variables/2). safe_pi(term_hash/2).
safe_pi((is)/2). safe_pi((=:=)/2). safe_pi((=\=)/2). safe_pi((<)/2).
safe_pi((=<)/2). safe_pi((>)/2). safe_pi((>=)/2).
safe_pi(between/3). safe_pi(succ/2). safe_pi(length/2). safe_pi(member/2).
safe_pi(memberchk/2). safe_pi(append/3). safe_pi(reverse/2). safe_pi(select/3).
safe_pi(nth0/3). safe_pi(nth1/3). safe_pi(sort/2). safe_pi(msort/2). safe_pi(keysort/2).
safe_pi(atom_length/2). safe_pi(atom_concat/3). safe_pi(sub_atom/5).
safe_pi(atom_chars/2). safe_pi(atom_codes/2). safe_pi(char_code/2).
safe_pi(atom_string/2).
safe_pi(number_chars/2). safe_pi(number_codes/2). safe_pi(atom_number/2).
safe_pi(atomic_list_concat/2). safe_pi(atomic_list_concat/3).
safe_pi(read_term_from_atom/3). safe_pi(random_between/3). safe_pi(sleep/1).
safe_pi(call/1). safe_pi(call/2). safe_pi(call/3). safe_pi(call/4).
safe_pi(call/5). safe_pi(call/6). safe_pi(call/7). safe_pi(call/8).
safe_pi(once/1). safe_pi(ignore/1). safe_pi(catch/3). safe_pi(setup_call_cleanup/3).
safe_pi(call_cleanup/2). safe_pi(forall/2). safe_pi(findall/3). safe_pi(findnsols/4).
safe_pi(bagof/3). safe_pi(setof/3). safe_pi(time/1).
safe_pi(assert/1). safe_pi(assert/2). safe_pi(asserta/1). safe_pi(asserta/2).
safe_pi(assertz/1). safe_pi(assertz/2). safe_pi(retract/1). safe_pi(retractall/1).
safe_pi(abolish/1). safe_pi(abolish/2).
% Like SWI Web Prolog, treat the shipped goal as data here.  The destination
% node applies its own profile and sandbox policy when proving it.
safe_pi(rpc/2). safe_pi(rpc/3).
safe_pi(promise/3). safe_pi(promise/4). safe_pi(promise_cleanup/1).
safe_pi(yield/2). safe_pi(yield/3).
safe_pi(runtime_property/1).
safe_pi(node_setting/2).

actor_safe_pi(self/1). actor_safe_pi(spawn/1). actor_safe_pi(spawn/2). actor_safe_pi(spawn/3).
actor_safe_pi(send/2). actor_safe_pi(send/3). actor_safe_pi(cancel/1). actor_safe_pi(! / 2).
actor_safe_pi(receive/1). actor_safe_pi(receive/2). actor_safe_pi(monitor/2).
actor_safe_pi(demonitor/1). actor_safe_pi(demonitor/2). actor_safe_pi(exit/1).
actor_safe_pi(exit/2). actor_safe_pi(register/2). actor_safe_pi(whereis/2).
actor_safe_pi(unregister/1). actor_safe_pi(output/1). actor_safe_pi(output/2).
% Source copied with src_predicates/1 may already contain the qualified
% terminal bridge produced by the writeln/1 rewrite.  It is capability-free:
% output is still confined to the actor's inherited terminal target.
actor_safe_pi(terminal_output/1). actor_safe_pi(terminal_output/2).
actor_safe_pi(write/1). actor_safe_pi(writeln/1). actor_safe_pi(nl/0).
actor_safe_pi(format/1). actor_safe_pi(format/2).
actor_safe_pi(input/2). actor_safe_pi(input/3).
actor_safe_pi(respond/3).
actor_safe_pi(make_ref/1). actor_safe_pi(flush/0).
actor_safe_pi(actors/1).
actor_safe_pi(toplevel_spawn/1). actor_safe_pi(toplevel_spawn/2).
actor_safe_pi(toplevel_call/2). actor_safe_pi(toplevel_call/3).
actor_safe_pi(toplevel_call_synch/3). actor_safe_pi(toplevel_call_synch/4).
actor_safe_pi(toplevel_next_synch/2). actor_safe_pi(toplevel_next_synch/3).
actor_safe_pi(toplevel_next/1). actor_safe_pi(toplevel_next/2).
actor_safe_pi(toplevel_halt/1). actor_safe_pi(toplevel_halt/2).
actor_safe_pi(toplevel_stop/1). actor_safe_pi(toplevel_abort/1).
actor_safe_pi(parallel/1). actor_safe_pi(first_solution/2). actor_safe_pi(first_solution/3).
actor_safe_pi(server_spawn/3). actor_safe_pi(server_spawn/4).
actor_safe_pi(server_request/3). actor_safe_pi(server_request/4).
actor_safe_pi(server_promise/3). actor_safe_pi(server_promise/4).
actor_safe_pi(server_yield/2). actor_safe_pi(server_yield/3). actor_safe_pi(server_yield/4).
actor_safe_pi(server_upgrade/2). actor_safe_pi(server_upgrade/3).
actor_safe_pi(server_halt/2). actor_safe_pi(server_stop/2).
actor_safe_pi(supervisor_spawn/2). actor_safe_pi(supervisor_spawn/3).
actor_safe_pi(supervisor_spawn_child/3).
actor_safe_pi(supervisor_terminate_child/3). actor_safe_pi(supervisor_delete_child/3).
actor_safe_pi(supervisor_respawn_child/3). actor_safe_pi(supervisor_which_children/2).
actor_safe_pi(supervisor_count_children/2). actor_safe_pi(supervisor_halt/1).
actor_safe_pi(supervisor_stop/1).

reject_format_meta_call(Format) :-
    format_text_atom(Format, Atom),
    ( sub_atom(Atom, _, 2, _, '~@')
    -> throw(error(permission_error(use, format_specifier, '~@'), format/3))
    ; true
    ).

format_text_atom(Format, Atom) :-
    ( atom(Format) -> Atom = Format
    ; packed_string(Format) -> string_codes(Format, Codes), atom_codes(Atom, Codes)
    ; is_list(Format) -> catch(atom_codes(Atom, Format), _, Atom = '')
    ; Atom = ''
    ).

% Runtime guard is required even after source validation because Format may be
% supplied through a variable.  Rendering to an atom prevents access to an
% ambient stream and produces the same single terminal event as SWI's actor
% I/O prelude.
sandbox_format(Format, Args) :-
    reject_format_meta_call(Format),
    format(atom(Text), Format, Args),
    actors:terminal_output(Text, [source(io)]).

sandbox_time(Module, Goal) :-
    get_time(Wall0),
    statistics(cputime, CPU0),
    statistics(inferences, Inferences0),
    State = time_state(Wall0, CPU0, Inferences0),
    ( call_cleanup(
          catch(call_in_context(Module, Goal), Error,
                ( sandbox_time_report(State), throw(Error) )),
          Deterministic = true),
      sandbox_time_report(State),
      ( Deterministic == true -> ! ; true )
    ; sandbox_time_report(State),
      fail
    ).

sandbox_time_report(time_state(Wall0, CPU0, Inferences0)) :-
    get_time(Wall1),
    statistics(cputime, CPU1),
    statistics(inferences, Inferences1),
    Wall is max(0, Wall1-Wall0),
    CPU is max(0, CPU1-CPU0),
    Inferences is max(0, Inferences1-Inferences0),
    format(atom(Text),
           '% ~3f seconds wall, ~3f seconds CPU, ~d inferences~n',
           [Wall, CPU, Inferences]),
    actors:terminal_output(Text, [source(io)]).

sandbox_sleep(Seconds) :-
    % Private actor modules do not inherit sleep/1, so sandboxed source is
    % still rewritten through this bridge.  Trealla v3.13.10 makes native
    % sleeps independent across threads and preserves thread_signal/2
    % interruption, so no mailbox-based timing workaround is needed.
    sleep(Seconds).

sandbox_between(Low, High, Value) :-
    ( High == infinite ; High == inf ),
    !,
    must_be(integer, Low),
    ( var(Value)
    -> integers_from(Low, Value)
    ; must_be(integer, Value),
      Value >= Low
    ).
sandbox_between(Low, High, Value) :-
    between(Low, High, Value).

integers_from(Value, Value).
integers_from(Low, Value) :-
    Next is Low + 1,
    integers_from(Next, Value).

sandbox_atom_string(Atom, String) :-
    atom_chars(Atom, String).

sandbox_random_member(Element, List) :-
    must_be(list, List),
    length(List, Length),
    Length > 0,
    random_between(1, Length, Index),
    nth1(Index, List, Element).

% Execute a pre-validated primitive in this module, where Trealla exposes its
% built-ins reliably. Short-lived private modules cannot resolve every native
% predicate from a compound meta-call.
sandbox_builtin_call(Goal) :-
    call(Goal).

% Read clauses from the current actor's submitted program only.  In
% particular, do not expose the bootstrap predicates, imported libraries, or
% node runtime to a source-level meta-interpreter.  The source marker also
% covers declared-but-empty dynamic predicates, for which clause/2 simply
% fails and lets an interpreter try its next rule.
sandbox_clause(_Mode, _Profile, Module, _AppPIs, Head, Body) :-
    allow_application_clause_goal(Head, Body),
    ( var(Head) -> throw(error(instantiation_error, clause/2)) ; true ),
    functor(Head, Name, Arity),
    context_module(Module, RuntimeModule),
    PI = Name/Arity,
    ( Name \== '$actor_unpack', call(RuntimeModule:'$actor_source_pi'(PI))
    -> call(RuntimeModule:clause(Head, Stored)),
       restore_receive(RuntimeModule, Stored, Original),
       restore_clause_body(RuntimeModule, Original, Body)
    ; throw(error(permission_error(access, procedure, Head), clause/2))
    ).

allow_application_clause_goal(Head, Body) :-
    ( nonvar(Head), Head = _:_
    -> throw(error(permission_error(call, sandboxed, clause(Head, Body)),
                   context(sandbox_policy:sandbox_check_goal/4,
                           module_qualification)))
    ; true
    ).

% This must precede every structural clause.  Otherwise a variable occurring
% inside an ordinary body such as human(X) unifies with one of the internal
% wrapper patterns below, commits at its cut, and expands recursively forever.
restore_clause_body(_Module, Term, Term) :- var(Term), !.
% Reflect the source-level terminal operation, as predicate export already
% does. Preserve the argument itself so head/body variable sharing survives.
restore_clause_body(_Module, actors:terminal_output(Term,Options),
                    write(Term)) :- Options == [source(io)], !.
restore_clause_body(_Module, actors:terminal_output(Term,Options),
                    writeln(Term)) :- Options == [source(io_line)], !.
restore_clause_body(Module,sandbox_policy:sandbox_library(_M,_P,_C,_A,Goal0),Goal) :- !,
    restore_clause_body(Module,Goal0,Goal).
restore_clause_body(Module,isolation:actor_library(_M,Goal0),Goal) :- !,
    restore_clause_body(Module,Goal0,Goal).
restore_clause_body(Module,
                    sandbox_policy:sandbox_clause(_M,_P,_C,_A,Head0,Body0),
                    clause(Head,Body)) :-
    !,
    restore_clause_body(Module, Head0, Head),
    restore_clause_body(Module, Body0, Body).
restore_clause_body(Module, Module:Inner0, Inner) :-
    !,
    restore_clause_body(Module, Inner0, Inner).
restore_clause_body(Module, sandbox_policy:sandbox_builtin_call(Goal0), Goal) :-
    !,
    restore_clause_body(Module, Goal0, Goal).
restore_clause_body(_Module, sandbox_policy:sandbox_sleep(Seconds),
                    sleep(Seconds)) :- !.
restore_clause_body(_Module,
                    sandbox_policy:sandbox_between(Low,High,Value),
                    between(Low,High,Value)) :- !.
restore_clause_body(_Module, sandbox_policy:sandbox_atom_string(Atom,String),
                    atom_string(Atom,String)) :- !.
restore_clause_body(_Module,
                    sandbox_policy:sandbox_random_member(Element,List),
                    random_member(Element,List)) :- !.
restore_clause_body(Module, sandbox_policy:sandbox_time(_Context, Goal0),
                    time(Goal)) :-
    !,
    restore_clause_body(Module, Goal0, Goal).
restore_clause_body(Module, sandbox_policy:Call0, Call) :-
    nonvar(Call0),
    functor(Call0, sandbox_call, Arity),
    Arity >= 5,
    Arity =< 12,
    !,
    Call0 =.. [sandbox_call,_Mode,_Profile,_Context,_PIs,Closure0|Extra0],
    restore_clause_body(Module, Closure0, Closure),
    restore_clause_args(Module, Extra0, Extra),
    Call =.. [call,Closure|Extra].
restore_clause_body(Module, [Head0|Tail0], [Head|Tail]) :-
    !,
    restore_clause_body(Module, Head0, Head),
    restore_clause_body(Module, Tail0, Tail).
restore_clause_body(_Module, Term, Term) :- atomic(Term), !.
restore_clause_body(Module, Term0, Term) :-
    Term0 =.. [Functor|Args0],
    restore_clause_args(Module, Args0, Args),
    Term =.. [Functor|Args].

restore_clause_args(_, [], []).
restore_clause_args(Module, [Arg0|Args0], [Arg|Args]) :-
    restore_clause_body(Module, Arg0, Arg),
    restore_clause_args(Module, Args0, Args).

actor_safe_pi(statechart_spawn/2).
actor_safe_pi(statechart_halt/2).
actor_safe_pi(statechart_halt/3).
actor_safe_pi(raise/1).
actor_safe_pi(in/1).

permitted_qualified_module(statechart_actor).
