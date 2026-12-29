% SPDX-License-Identifier: MIT

:- module(toplevel_actors,
       [ spawn/1,                % :Goal
         spawn/2,                % :Goal, -Pid
         spawn/3,                % :Goal, -Pid, +Options
         self/1,                 % -Pid
         monitor/2,              % +PidOrName, -Ref
         demonitor/1,            % +Ref
         demonitor/2,            % +Ref, +Options
         register/2,             % +Name, +Pid
         unregister/1,           % +Name
         whereis/2,              % +Name, -Pid
         exit/1,                 % +Reason
         exit/2,                 % +Pid, +Reason
         send/2,                 % +Pid, +Message
         send/3,                 % +Pid, +Message, +Options
         cancel/1,               % +Id
         (!)/2,                  % +Pid, +Message
         input/2,                % +Prompt, -Answer
         input/3,                % +Prompt, -Answer, +Options
         respond/3,              % +Pid, +Ref, +Answer
         output/1,               % +Term
         output/2,               % +Term, +Options
         actors/1,              % -Pids
         receive/1,              % +ReceiveClauses
         receive/2,              % +ReceiveClauses, +Options
         make_ref/1,             % -Ref
         flush/0,

         offset/2,               % +N, :Goal

         toplevel_spawn/1,       % -Pid
         toplevel_spawn/2,       % -Pid, +Options
         toplevel_call/2,        % +Pid, :Goal
         toplevel_call/3,        % +Pid, :Goal, +Options
         toplevel_call_synch/3, toplevel_call_synch/4,
         toplevel_next_synch/2, toplevel_next_synch/3,
         toplevel_next/1,        % +Pid
         toplevel_next/2,        % +Pid, +Options
         toplevel_halt/1,        % +Pid
         toplevel_halt/2,        % +Pid, -Reply
         toplevel_stop/1,        % +Pid
         toplevel_abort/1,       % +Pid

         op(800,  xfx, !),
         op(200,  xfx, @),
         op(1000, xfy, if)
       ]).

/** <module> Toplevel actors -- shell-style control of goal execution

This module builds a small Prolog toplevel protocol on top of the actor
primitives from actors.pl.  A toplevel actor is an ordinary actor
running a simple state machine (PTCP) that accepts commands from
another process and sends back answer terms.

## Answer terms {#toplevel-answers}

Every answer term carries the PID of the toplevel actor as its first
argument, allowing the receiver to correlate replies when multiple
toplevels are in flight:

  - `success(Pid, Slice, More)` -- Slice is a list of Template
    bindings; More is `true` if there are further solutions, `false`
    if this is the final batch.
  - `failure(Pid)` -- Goal produced no solutions.
  - `error(Pid, Error)` -- Goal threw Error.

## PTCP state machine {#toplevel-ptcp}

A toplevel actor cycles through three states:

  - **s1** -- idle, waiting for a `'$call'(Goal, Options)` message.
    After receiving one, it computes the first answer slice and sends
    it to the target.  If More=true it moves to s3; otherwise it
    either stays in s1 (session mode) or exits.
  - **s2** -- internal helper: calls answer/5 to compute one slice and
    attaches the Pid.
  - **s3** -- waiting for `'$next'(Options)` (next batch) or `'$stop'`
    (discard remaining solutions).  On `'$next'` it backtracks into
    the goal to fetch the next slice.  On `'$stop'` it returns to s1
    (session mode) or exits.

## Paging {#toplevel-paging}

The goal itself is wrapped in `call_cleanup/2`. Trealla binds the cleanup
marker before returning a deterministic final solution, just as SWI does.
The actor can therefore mark an exact-size final page `More=false` without
speculatively executing a solution from the next page. Solutions are copied
into a mutable page accumulator, and `toplevel_next/2` resumes the original
goal choicepoint after optionally changing the page limit.

## Trealla port notes {#toplevel-trealla}

The toplevel has one active query per actor. Its page values, count, limit
and answer target live in per-thread nonbacktrackable storage. Each new call
resets them before entering the goal. This preserves updates between pages
and across exception unwinding without mutating terms shared with clauses.

@author Torbjorn Lager
*/


:- use_module(native_thread_control, []).
:- use_module(answer_terms,[check_answer_term/1,finite_query_error/2]).
:- use_module('./actors.pl').
:- use_module(isolation).
:- use_module(parallel, []).
:- use_module(resource_policy).
:- use_module(node_settings, [node_setting/2]).
:- use_module(rpc,
              [rpc/2,rpc/3,promise/3,promise/4,promise_cleanup/1,
               yield/2,yield/3,runtime_property/1]).

% A fixed execution entry keeps rebuilt native controls out of offset/2's
% dynamically qualified goal argument, preserving their control scope.
run_worker_query(Goal) :- call(Goal).

% Source-less calls execute here; choose the actor's private module explicitly
% rather than relying on transitive meta-predicate import qualification.
parallel(Goals) :-
    worker_query_module(Module),
    parallel:parallel_in(Module, Goals).
first_solution(Solution, Goals) :-
    first_solution(Solution, Goals, [on_fail(continue),on_error(stop)]).
first_solution(Solution, Goals, Options) :-
    worker_query_module(Module),
    parallel:first_solution_in(Module, Solution, Goals, Options).
worker_query_module(Module) :-
    self(Pid),
    ( isolation:actor_module(Pid, Private) -> Module = Private
    ; Module = toplevel_actors
    ).

:- meta_predicate(toplevel_spawn(-, :)).
:- multifile hook_toplevel_spawn/3.



%!  offset(+N, :Goal) is nondet.
%
%   Skip the first N solutions of Goal, then succeed for each remaining
%   solution on backtracking.  This is a Trealla built-in; the
%   declaration here merely makes it importable from this module.


                /*******************************
                *           TOPLEVEL          *
                *******************************/

%!  toplevel_spawn(-Pid) is det.
%!  toplevel_spawn(-Pid, +Options) is det.
%
%   Spawn a new toplevel (PTCP) actor.  The actor starts in state s1
%   awaiting `'$call'` commands.  Options:
%
%     - session(+Bool)
%       If `true`, the PTCP loops back to state s1 after each
%       completed call, allowing the same actor to handle multiple
%       successive goals.  Default: `false` (actor exits after one
%       call).
%     - target(+PidOrName)
%       Actor that should receive answer, output, and prompt messages.
%       Default: the calling process.
%     - time_limit(+SecondsOrInfinite)
%       Wall-time ceiling for each active computation slice. The timer is
%       suspended while a result page waits for the next protocol command.
%       The node-owner ceiling may only be tightened by this option.
%     - idle_limit(+SecondsOrInfinite)
%       Maximum wait in the idle and paging states. The node-owner ceiling
%       may only be tightened by this option.
%
%   Standard spawn/3 options such as `monitor(true)` are also accepted
%   and forwarded to spawn/3.

toplevel_spawn(Pid) :-
    toplevel_spawn(Pid, []).

toplevel_spawn(Pid, Options0) :-
    strip_module(Options0, SourceModule, Options1),
    validate_toplevel_spawn_options(Options1,runtime),
    (hook_toplevel_spawn(Pid,SourceModule,Options1) -> true
    ; local_toplevel_spawn(Pid,SourceModule,Options1)).

local_toplevel_spawn(Pid, SourceModule, Options1) :-
    isolation:rewrite_source_options(Options1, SourceModule, Options),
    self(Self),
    option(target(Target), Options, Self),
    option(session(Continue), Options, false),
    option(time_limit(RequestedTime), Options, infinite),
    option(idle_limit(RequestedIdle), Options, infinite),
    effective_time_limit(RequestedTime, TimeLimit),
    effective_idle_limit(RequestedIdle, IdleLimit),
    remove_lifecycle_options(Options, SpawnOptions),
    spawn_runtime(session(Pid, Target, Continue, TimeLimit, IdleLimit), Pid,
          ['$entry_context'(caller)|SpawnOptions]).

validate_toplevel_spawn_options(Options,Scope) :-
    validate_toplevel_spawn_options(Options,Scope,toplevel_actors:toplevel_spawn/2).
validate_toplevel_spawn_options(Options,Scope,Context) :-
    actors:validate_spawn_wrapper_options(Options,Scope,Context,
        [session-boolean,time_limit-seconds(time_limit),idle_limit-seconds(idle_limit)]).

remove_lifecycle_options([], []).
remove_lifecycle_options([session(_)|Options],Rest) :- !,
    remove_lifecycle_options(Options,Rest).
remove_lifecycle_options([time_limit(_)|Options], Rest) :- !,
    remove_lifecycle_options(Options, Rest).
remove_lifecycle_options([idle_limit(_)|Options], Rest) :- !,
    remove_lifecycle_options(Options, Rest).
remove_lifecycle_options([Option|Options], [Option|Rest]) :-
    remove_lifecycle_options(Options, Rest).


                /*******************************
                *      PTCP STATE MACHINE     *
                *******************************/

%!  session(+Pid, +Target, +Continue, +TimeLimit, +IdleLimit) is det.
%
%   Entry point for a toplevel actor.  Wraps the state machine in a
%   catch that restarts the session from s1 if a goal is aborted via
%   toplevel_abort/1 (which signals `'$abort_goal'`).

session(Pid, Target, Continue, TimeLimit, IdleLimit) :-
    % Input belongs to the PTCP client, which can differ from an inherited
    % browser terminal for nested toplevels. Ordinary output keeps using the
    % inherited terminal target.
    actors:set_input_target(Target),
    catch(session_running(Pid, Target, Continue, TimeLimit, IdleLimit),
          '$resource_idle',
          true).

session_running(Pid, Target, Continue, TimeLimit, IdleLimit) :-
    catch(state_1(Pid, Target, Continue, TimeLimit, IdleLimit),
          '$abort_goal',
          ( forall(hook_abort_ack(Pid, Target), true),
            session_running(Pid, Target, Continue, TimeLimit, IdleLimit) )).

:- multifile hook_abort_ack/2.


%!  state_1(+Pid, +Target0, +Continue) is det.
%
%   State s1: idle.  Blocks in receive waiting for a
%   `'$call'(Goal, Options)` message.  On receipt, extracts options
%   and dispatches to run_call/6 which drives the paged enumeration.
%   In session mode loops back to s1 after the call completes.

% Backtrack between completed calls only. All answers and continuation
% commands for one call stay inside run_session_call/4.
state_1(Pid, Target0, Continue, TimeLimit, IdleLimit) :-
    repeat,
    (   run_session_call(Pid, Target0, TimeLimit, IdleLimit)
    ->  Continue == false
    ;   !, fail
    ), !.

run_session_call(Pid, Target0, TimeLimit, IdleLimit) :-
    receive_with_idle_limit({
        '$call'(Goal, Options) ->
            drain_stale_commands,
            set_request_reference(Options),
            option(template(Template), Options, Goal),
            option(offset(Offset),     Options, 0),
            % Keep an omitted limit distinct from every finite integer: only
            % finite pages may deliver a prefix before an ordinary exception.
            ( option(limit(RequestedLimit), Options)
            -> effective_solution_limit(RequestedLimit, Limit0)
            ; Limit0 = all
            ),
            option(once(Once),          Options, false),
            option(target(Target1),    Options, Target0),
            isolation:execution_goal(Goal, ExecutionGoal),
            once_execution_goal(Once, ExecutionGoal, RunGoal),
            run_call(Pid, RunGoal, Template, Offset, Limit0, Target1,
                     TimeLimit, IdleLimit)
        }, IdleLimit).

once_execution_goal(true, Goal, once(Goal)) :- !.
once_execution_goal(false, Goal, Goal) :- !.
once_execution_goal(Once, _, _) :-
    throw(error(domain_error(boolean, Once), toplevel_call/3)).

% Discard only commands skipped before the call selected above. Commands sent
% after the call are still in the native queue and remain available to the
% running query or paging state.
drain_stale_commands :-
    actors:discard_deferred(toplevel_actors:stale_command).

stale_command('$next'(_)).
stale_command('$stop').
stale_command('$input'(_, _)).
stale_command('$input'(_, _, _)).

receive_with_idle_limit(Clauses, infinite) :- !, receive(Clauses).
receive_with_idle_limit(Clauses, IdleLimit) :-
    receive(Clauses, [timeout(IdleLimit),
                      on_timeout(throw('$resource_idle'))]).


%!  run_call(+Pid, +Goal, +Template, +Offset, +Limit, +Target, +TimeLimit, +IdleLimit) is det.
%
%   Each toplevel actor runs one query at a time. Reset its thread-local
%   page state before enumeration so the current page survives backtracking.
%
%   `'$abort_goal'` is re-thrown unchanged so that session/3's outer
%   catch can restart the actor in state s1.  `actor_exit` escapes to
%   the actor's termination handling once exit/1 has committed a reason,
%   including while the query waits between pages.  All other exceptions,
%   including a user-thrown `actor_exit`, are reported as
%   `error(Pid, Error)` on the current target.

run_call(Pid, Goal, Template, Offset, Limit0, Target1,
         TimeLimit, IdleLimit) :-
    % Keep the page state bound across exception unwinding.
    PageCount = '$ptcp_page_limit',
    nb_setval(PageCount, Limit0),
    functor(Target, target, 1),
    arg(1, Target, Target1),
    nb_setval('$ptcp_answer_target', Target1),
    PageState = '$ptcp_page_count',
    nb_setval(PageState, 0),
    page_values_put([]),
    resource_timer_put(none),
    catch(
        ( arm_call_timer(TimeLimit),
          drive(Pid, Goal, Template, Offset, PageCount, PageState, Target,
                TimeLimit, IdleLimit),
          disarm_call_timer
        ),
        Error0,
        ( disarm_call_timer,
          finite_query_error(Error0, FiniteError),
          normalize_resource_exception(FiniteError, Error),
          handle_error(Pid, PageCount, PageState, Target, Target1, IdleLimit, Error) )),
    !.

arm_call_timer(TimeLimit) :-
    create_resource_timer(TimeLimit, Timer),
    resource_timer_put(Timer).

disarm_call_timer :-
    ( resource_timer_get(Timer) -> true ; Timer = none ),
    ( Timer == none -> true
    ; disarm_resource_timer(Timer),
      resource_timer_put(none)
    ).

resource_timer_put(Timer) :-
    nb_setval('$ptcp_resource_timer', Timer).

resource_timer_get(Timer) :-
    nb_current('$ptcp_resource_timer', Timer).

handle_error(_, _, _, _, _, _, '$abort_goal') :- !,
    throw('$abort_goal').
handle_error(_, _, _, _, _, _, '$resource_idle') :- !,
    throw('$resource_idle').
% Only an exit already committed by actors:exit/1 escapes to start/5. A user
% goal throwing the same atom remains an ordinary query error.
handle_error(_, _, _, _, _, _, actor_exit) :-
    actor_terminating, !,
    throw(actor_exit).
handle_error(Pid, Count, State, Target, _, IdleLimit, Error) :-
    nb_current(Count, Limit), Limit \== all,
    nonvar(State),
    nb_current(State, Got), Got > 0,
    \+ resource_time_error(Error),
    !,
    page_values(State, Slice),
    clear_page(State),
    answer_target(Target, Out),
    send_answer(Out, success(Pid, Slice, true)),
    receive_with_idle_limit({
        '$next'(Options) ->
            apply_next(Options, Count, Target),
            answer_target(Target, Next),
            send_answer(Next, error(Pid, Error))
        ; '$stop' -> true
    }, IdleLimit).
handle_error(Pid, _, _, Target, Orig, _, Error) :-
    (   nonvar(Target), Target = target(_)
    ->  answer_target(Target, Out)
    ;   Out = Orig
    ),
    send_answer(Out, error(Pid, Error)).

resource_time_error(Error) :-
    nonvar(Error),
    Error = error(resource_error(time), _).


%!  drive(+Pid, +Goal, +Template, +Offset, +PageCount, +PageState,
%!        +Target, +IdleLimit) is det.
%
%   Step through Goal one solution at a time. call_cleanup/2 binds Det on a
%   deterministic final solution, so a full final page can be reported
%   without probing the next solution. When Det remains unbound, page/5
%   suspends before backtracking into Goal.

drive(Pid, Goal, Template, Offset, PageCount, PageState, Target,
      TimeLimit, IdleLimit) :-
    ( call_cleanup(call_with_policy_inference_limit(offset(Offset, Goal)),
                   Det = true),
      drive_solution(Pid, Template, Det, PageCount, PageState, Target,
                     TimeLimit, IdleLimit)
    ; drive_exhausted(Pid, PageState, Target)
    ),
    !.

drive_solution(Pid, Template, Det, PageCount, PageState, Target,
               TimeLimit, IdleLimit) :-
    check_answer_term(Template),
    copy_term(Template, Value),
    page_add(PageState, Value, Got),
    nb_current(PageCount, Limit),
    ( Limit \== all, Got >= Limit
    -> page_values(PageState, Slice),
       answer_target(Target, Out),
       ( nonvar(Det)
       -> send_answer(Out, success(Pid, Slice, false))
       ;  disarm_call_timer,
          send_answer(Out, success(Pid, Slice, true)),
          page(PageCount, PageState, Target, TimeLimit, IdleLimit)
       )
    ; nonvar(Det)
    -> page_values(PageState, Slice),
       answer_target(Target, Out),
       send_answer(Out, success(Pid, Slice, false))
    ; fail
    ).

drive_exhausted(Pid, PageState, Target) :-
    nb_current(PageState, Got),
    answer_target(Target, Out),
    ( Got =:= 0 -> send_answer(Out, failure(Pid))
    ; page_values(PageState, Slice), send_answer(Out, success(Pid, Slice, false))
    ).

set_request_reference(Options) :-
    option('$request_ref'(Ref), Options, none),
    nb_setval('$ptcp_request_ref', Ref).

send_answer(Target, Answer) :-
    ( nb_current('$ptcp_request_ref', Ref), Ref \== none
    -> Target ! '$toplevel_reply'(Ref, Answer)
    ; Target ! Answer ).

% The page limit, count and answer target survive backtracking within this call.
answer_target(Target, Value) :-
    ( nb_current('$ptcp_answer_target', Current) -> Value = Current
    ; arg(1, Target, Value) ).

page_add(PageState, Value, Count) :-
    page_values_get(Rev0),
    nb_current(PageState, Count0),
    Count is Count0 + 1,
    page_values_put([Value|Rev0]),
    nb_setval(PageState, Count).

page_values(_PageState, Values) :-
    page_values_get(Reversed),
    reverse(Reversed, Values).

clear_page(PageState) :-
    page_values_put([]),
    nb_setval(PageState, 0).

page_values_put(Values) :-
    nb_setval('$ptcp_page_values', Values).

page_values_get(Values) :-
    nb_current('$ptcp_page_values', Values).


%!  page(+PageCount, +PageState, +Target, +IdleLimit) is semidet.
%
%   State s3: after a More=true slice, wait for the next protocol
%   command.  On `'$next'(Options)` apply any `limit(NewN)` or
%   `target(NewT)` updates using actor-local nonbacktrackable state,
%   clear the page and fail to backtrack into Goal for the next solution.
%   On `'$stop'` succeed deterministically; drive/9 then cuts the lingering
%   goal choicepoint.

page(PageCount, PageState, Target, TimeLimit, IdleLimit) :-
    receive_with_idle_limit({
        '$next'(Options) ->
            apply_next(Options, PageCount, Target),
            clear_page(PageState),
            arm_call_timer(TimeLimit),
            fail ;
        '$stop' ->
            true
    }, IdleLimit).

apply_next(Options, Count, _Target) :-
    set_request_reference(Options),
    (   memberchk(limit(NewLim), Options),
        integer(NewLim), NewLim > 0
    ->  effective_solution_limit(NewLim, EffectiveLimit),
        nb_setval(Count, EffectiveLimit)
    ;   true
    ),
    (   memberchk(target(NewT), Options),
        nonvar(NewT)
    ->  nb_setval('$ptcp_answer_target', NewT)
    ;   true
    ).


                /*******************************
                *           PUBLIC API        *
                *******************************/

%!  toplevel_call(+Pid, :Goal) is det.
%!  toplevel_call(+Pid, :Goal, +Options) is det.
%
%   Ask the toplevel actor Pid to evaluate Goal.  The answer is sent
%   asynchronously to the target (default: the calling process).
%   Options:
%
%     - template(+Template)
%       Term whose bindings are collected in the answer Slice.
%       Default: Goal itself.
%     - offset(+N)
%       Skip the first N solutions.  Default: 0.
%     - limit(+N)
%       Maximum solutions per page.  Default: a very large number.
%     - target(+Pid)
%       Override the answer target.  Default: the caller.

toplevel_call(Pid, Goal) :-
    toplevel_call(Pid, Goal, []).

toplevel_call(Pid, Goal0, Options) :-
    validate_once_options(Options),
    toplevel_call_validated(Pid, Goal0, Options).

validate_once_options(Options) :-
    must_be(list, Options),
    forall((member(Option, Options), nonvar(Option), Option = once(Value)),
           actors:validate_spawn_value(boolean,Value)).

toplevel_call_validated(Pid, Goal0, Options) :-
    remote_toplevel_route(Pid,Node),!,
    distribution:remote_toplevel_call_routed(Node,Pid,Goal0,Options).
toplevel_call_validated(Pid, Goal0, Options) :-
    ( nonvar(Goal0), Goal0 = Qualified:_Goal, atom(Qualified)
    -> Goal = Goal0
    ; strip_module(Goal0, _, Goal)
    ),
    Pid ! '$call'(Goal, Options).

% A registered remote route uses the checked WebSocket query command rather
% than sending sender-private execution helpers as a raw actor message.
remote_toplevel_route(Pid,remote_node(URL,_,Writer)) :-
    nonvar(Pid),Pid=_@URL,
    current_predicate(distribution:remote_pid_writer/3),
    distribution:remote_pid_writer(Pid,Writer,_).


%!  toplevel_next(+Pid) is det.
%!  toplevel_next(+Pid, +Options) is det.
%
%   Request the next batch of solutions from a suspended PTCP (one
%   that sent `success(_, _, true)` for the previous page).  Options:
%
%     - limit(+N)
%       Change the per-page limit from this batch onwards.
%     - target(+Pid)
%       Switch the answer target from this batch onwards.

toplevel_next(Pid) :-
    toplevel_next(Pid, []).

toplevel_next(Pid, Options) :-
    Pid ! '$next'(Options).


%! toplevel_call_synch(+Pid, :Goal, -Answer, :Options) is semidet.
% One correlated reply; a receive timeout does not cancel the computation.
:- meta_predicate toplevel_call_synch(+,0,-), toplevel_call_synch(+,0,-,:),
                  toplevel_next_synch(+,-), toplevel_next_synch(+,-,:).
toplevel_call_synch(Pid,Goal,Answer) :-
    toplevel_call_synch(Pid,Goal,Answer,[]).
toplevel_call_synch(Pid,Goal,Answer,Options) :-
    synchronous_toplevel(call,Pid,Goal,Answer,Options).
toplevel_next_synch(Pid,Answer) :-
    toplevel_next_synch(Pid,Answer,[]).
toplevel_next_synch(Pid,Answer,Options) :-
    synchronous_toplevel(next,Pid,true,Answer,Options).

synchronous_toplevel(Kind,Pid0,Goal0,Answer,Options0) :-
    synchronous_pid(Pid0,Pid),
    strip_module(Goal0,GoalModule,Goal),
    strip_module(Options0,OptionModule,RawOptions),
    (nonvar(OptionModule) -> ContextOptions=Options0
    ; self(Self),isolation:actor_source_module(Self,Source) -> ContextOptions=Source:RawOptions
    ; nonvar(GoalModule) -> ContextOptions=GoalModule:RawOptions
    ; ContextOptions=user:RawOptions),
    synchronous_options(Kind,ContextOptions,Caller,Query,Wait),
    (remote_toplevel_route(Pid,Node) ->
        append(Query,Wait,Options),
        (Kind==call -> distribution:synchronous_remote(call,Node,Pid,Goal,Caller,Answer,Caller:Options,caller)
        ; distribution:synchronous_remote(next,Node,Pid,true,Caller,Answer,Caller:Options,caller))
    ; compound(Pid),functor(Pid,@,2) ->
        throw(error(permission_error(use,toplevel_correlation,Pid),synchronous_toplevel/5))
    ; make_ref(RequestRef),
      setup_call_cleanup(monitor(Pid,MonitorRef),
        once(( (Kind==call -> toplevel_call(Pid,Goal,['$request_ref'(RequestRef)|Query])
          ; toplevel_next(Pid,['$request_ref'(RequestRef)|Query])),
          synchronous_answer(Pid,MonitorRef,RequestRef,Answer,Caller,Wait))),
        demonitor(MonitorRef,[flush]))
    ).

synchronous_pid(Pid0,Pid) :-
    must_be(nonvar,Pid0),
    (atom(Pid0) -> whereis(Pid0,Pid),
        (Pid==undefined -> throw(error(existence_error(actor_name,Pid0),context(toplevel_actors:toplevel_call_synch/4,'no actor registered under name'))) ; true)
    ; integer(Pid0) -> Pid=Pid0
    ; compound(Pid0),functor(Pid0,@,2) -> Pid=Pid0
    ; throw(error(domain_error(toplevel_pid,Pid0),synchronous_toplevel/5))).

synchronous_options(Kind,Options0,Caller,[target(Self)|Query],Wait) :-
    strip_module(Options0,Caller0,Options),
    (nonvar(Caller0) -> Caller=Caller0
    ; self(Actor),isolation:actor_source_module(Actor,Source) -> Caller=Source
    ; Caller=user),
    catch((must_be(list,Options),self(Self),
           split_synchronous_options(Options,Kind,Self,Query,Wait)),
      error(Formal,_),
      ( (Kind==call -> PI=toplevel_call_synch/4 ; PI=toplevel_next_synch/3),
        throw(error(Formal,context(toplevel_actors:PI,'invalid synchronous toplevel option'))))).
split_synchronous_options([],_,_,[],[]).
split_synchronous_options([Option|Options],Kind,Self,Query,Wait) :-
    must_be(nonvar,Option),
    (compound(Option),functor(Option,Name,1),
     synchronous_option(Kind,Name,Destination,Type) ->
        arg(1,Option,Value),synchronous_option_value(Type,Value,Self),
        (Destination==query -> Query=[Option|Qs],Wait=Ws
        ; Destination==wait -> Query=Qs,Wait=[Option|Ws]
        ; Query=Qs,Wait=Ws)
    ; (Kind==call -> Domain=toplevel_call_synch_option ; Domain=toplevel_next_synch_option),
      throw(error(domain_error(Domain,Option),split_synchronous_options/5))),
    split_synchronous_options(Options,Kind,Self,Qs,Ws).
synchronous_option(_,target,routing,target).
synchronous_option(_,timeout,wait,timeout).
synchronous_option(_,on_timeout,wait,callable).
synchronous_option(_,limit,query,positive_integer).
synchronous_option(call,template,query,term).
synchronous_option(call,offset,query,nonneg).
synchronous_option(call,once,query,boolean).
synchronous_option_value(term,_,_) :- !.
synchronous_option_value(boolean,Value,_) :- !,actors:validate_spawn_value(boolean,Value).
synchronous_option_value(target,Target,Self) :- !,
    must_be(nonvar,Target),
    (Target==Self -> true ; throw(error(domain_error(synchronous_toplevel_target,Target),synchronous_options/5))).
synchronous_option_value(timeout,T,_) :- !,
    must_be(number,T),
    (T>=0 -> true ; throw(error(domain_error(not_less_than_zero,T),synchronous_options/5))).
synchronous_option_value(positive_integer,N,_) :- !,
    must_be(integer,N),
    (N>0 -> true ; throw(error(domain_error(positive_integer,N),synchronous_options/5))).
synchronous_option_value(Type,Value,_) :- must_be(Type,Value).

synchronous_answer(Pid,MonRef,RequestRef,Answer,Caller,Options) :-
    option(on_timeout(Callback),Options,true),
    (option(timeout(T),Options) ->
        (T>0 -> get_time(Now),Deadline is Now+T,Wait=[deadline(Deadline)]
        ; Wait=[timeout(0)])
    ; Wait=[]),
    once(synchronous_receive(Pid,MonRef,RequestRef,Answer,Caller,Callback,Wait)).
synchronous_receive(Pid,MonRef,RequestRef,Answer,Caller,Callback,Wait) :-
    receive({
      '$toplevel_reply'(ReplyRef,Reply) if toplevel_actors:synchronous_reply_pid(Reply,Pid) ->
        (ReplyRef==RequestRef -> Answer=Reply
        ; toplevel_actors:synchronous_receive(Pid,MonRef,RequestRef,Answer,Caller,Callback,Wait));
      down(_,Ref,Reason) if Ref==MonRef -> throw(toplevel_down(Reason))
    },[on_timeout(toplevel_actors:synchronous_callback(Caller,Callback))|Wait]).
synchronous_reply_pid(success(P,_,_),Pid) :- P==Pid.
synchronous_reply_pid(failure(P),Pid) :- P==Pid.
synchronous_reply_pid(error(P,_),Pid) :- P==Pid.
synchronous_callback(Caller,Callback) :- call(Caller:Callback).

%!  toplevel_halt(+Pid) is det.
%!  toplevel_halt(+Pid, -Reply) is det.
%
%   Terminate a toplevel from any protocol state.  The two-argument form
%   waits for termination and retains the SWI API's historical `true` reply.

toplevel_halt(Pid) :-
    exit(Pid, true).

% The private reference identifies this observation even when monitor/2
% canonicalizes a qualified address to another public pid representation.
toplevel_halt(Pid, true) :-
    setup_call_cleanup(
        monitor(Pid, Ref),
        ( toplevel_halt(Pid),
          receive({down(_, Ref, _) -> true})
        ),
        demonitor(Ref, [flush])
    ).


%!  toplevel_stop(+Pid) is det.
%
%   Discard remaining solutions and return the PTCP to state s1
%   (if it was spawned with session(true)).  Sends `'$stop'` to Pid.

toplevel_stop(Pid) :-
    Pid ! '$stop'.


%!  toplevel_abort(+Pid) is det.
%
%   Abort the goal currently running inside the toplevel.  Sends the
%   `'$abort_goal'` exception to Pid via thread_signal/2, causing the
%   PTCP to unwind its current goal and restart in state s1.  If Pid
%   no longer exists the call succeeds silently.

toplevel_abort(Pid) :-
    ( actors:actor_thread(Pid, Thread) ->
        catch(native_thread_control:signal(Thread, throw('$abort_goal')),
              error(existence_error(_,_), _),
              true)
    ; true
    ).
