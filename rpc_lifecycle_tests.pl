% SPDX-License-Identifier: MIT
:- use_module(rpc).
:- use_module('./actors.pl',[make_ref/1]).
:- dynamic lifecycle_diagnostics/0.

% Opt-in investigation trace; ordinary regression output stays unchanged.
lifecycle_stage(Stage) :-
    (lifecycle_diagnostics -> writeq(stage(Stage)),nl,flush_output ; true).

% Keep test failures, exceptions and non-returning operations distinguishable.
lifecycle_step(Stage,Goal) :-
    lifecycle_stage(enter(Stage)),
    catch((call(Goal) -> Outcome=success ; Outcome=failure),Error,Outcome=exception(Error)),
    lifecycle_stage(leave(Stage,Outcome)),
    (Outcome==success -> true
    ; Outcome=exception(E) -> throw(E)
    ; fail).

lifecycle_diagnostic_tests :-
    assertz(lifecycle_diagnostics),
    forall(member(Case,[lifecycle_collection,lifecycle_expiry,lifecycle_cleanup,
        lifecycle_retry,lifecycle_collector_interruption,lifecycle_waiting_disposal,
        lifecycle_hard_cancel_cleanup,lifecycle_startup_rollback,lifecycle_delivery_race]),
        (lifecycle_stage(begin(Case)),call(Case),lifecycle_stage(end(Case)))),
    writeln('Promise lifecycle: all regressions passed').

rpc_lifecycle_tests :-
    lifecycle_collection,
    lifecycle_expiry,
    lifecycle_cleanup,
    lifecycle_retry,
    lifecycle_collector_interruption,
    lifecycle_waiting_disposal,
    lifecycle_hard_cancel_cleanup,
    lifecycle_startup_rollback,
    lifecycle_delivery_race,
    writeln('Promise lifecycle: all regressions passed').

start_test_promise(Delay,Expiry,Ref,Resources) :-
    make_ref(Ref),
    rpc:start_promise_setup(Ref,user:start_test_threads(Ref,Delay,Expiry,Resources)).
start_test_threads(Ref,Delay,Expiry,resources(Q,W,T)) :-
    rpc:start_promise_threads(Ref,
        rpc:promise_worker_run(user:(sleep(Delay),Result=success([ok],false)),Result,Ref),Expiry),
    % Capture handles before releasing the startup gate. Even a short-lived
    % expiry cannot retire the record before the fixture has its snapshot.
    once(rpc:promise_state(Ref,Q,W,T,_,_,_)).

resources(Ref,resources(Q,W,T)) :-
    rpc:promise_transaction(rpc:promise_state(Ref,Q,W,T,_,_,_Owner)).
% Record and queue retirement are one transaction. Inspect them together under
% that mutex; detached worker/timer retirement is checked separately afterwards.
assert_disposed(Ref,resources(Q,W,T)) :-
    lifecycle_stage(disposal(Ref,record_and_queue)),
    await(user:disposal_complete(Ref,Q),200),
    lifecycle_stage(disposal(Ref,worker(W))),await(user:thread_gone(W),200),
    lifecycle_stage(disposal(Ref,timer(T))),await(user:thread_gone(T),200),
    lifecycle_stage(disposal(Ref,done)).
disposal_snapshot(Ref,Q,Snapshot) :-
    rpc:promise_transaction(
        ((rpc:promise_state(Ref,_,_,_,_,_,_) -> HasRecord=true ; HasRecord=false),
         (queue_exists(Q) -> HasQueue=true ; HasQueue=false),
         Snapshot=resources(HasRecord,HasQueue))).
disposal_complete(Ref,Q) :-
    lifecycle_step(disposal_snapshot(Ref,Q),disposal_snapshot(Ref,Q,Snapshot)),
    (Snapshot==resources(false,false) -> true
    ; lifecycle_stage(disposal_pending(Ref,Snapshot)),fail).
queue_exists(Q) :- catch(message_queue_property(Q,size(_)),_,fail).
thread_gone(none) :- !.
thread_gone(T) :-
    lifecycle_stage(property_begin(T)),
    (catch(thread_property(T,status(_)),_,fail) -> Present=true ; Present=false),
    lifecycle_stage(property_end(T,Present)),Present==false.

% Commit to a completed wait: failure in a later assertion must not backtrack
% through earlier polling attempts and fabricate a wait-exhaustion diagnostic.
await(Goal,N) :-
    get_time(Start),lifecycle_stage(wait_begin(Goal,N)),
    once(await_poll(Goal,N,N,Start)),
    get_time(End),Elapsed is End-Start,
    lifecycle_stage(wait_complete(Goal,Elapsed)).
await_poll(Goal,Left,Initial,Start) :-
    (call(Goal) -> true
    ; Left>0 -> sleep(0.005),Next is Left-1,await_poll(Goal,Next,Initial,Start)
    ; get_time(End),Elapsed is End-Start,
      throw(error(lifecycle_wait_timeout(Goal,Initial,Elapsed),rpc_lifecycle_tests/0))).

lifecycle_collection :-
    start_test_promise(0.03,300,Ref,R),
    yield(Ref,Answer),Answer==success([ok],false),assert_disposed(Ref,R),
    start_test_promise(0.03,300,Mismatch,MR),
    \+ yield(Mismatch,wrong),assert_disposed(Mismatch,MR),
    writeln('collection and output mismatch reclaim queues and threads: ok').
lifecycle_expiry :-
    start_test_promise(60,0.03,Ref,R),
    await(user:reference_gone(Ref),200),assert_disposed(Ref,R),expect_gone(Ref),
    writeln('expiry stops outstanding worker and reclaims resources: ok').
lifecycle_cleanup :-
    start_test_promise(60,300,Ref,R),
    promise_cleanup(Ref),promise_cleanup(Ref),
    assert_disposed(Ref,R),expect_gone(Ref),
    writeln('explicit cleanup reclaims resources and is idempotent: ok').
lifecycle_retry :-
    start_test_promise(60,300,Ref,R),yield(Ref,Early,[timeout(0)]),Early==timeout,
    once(rpc:promise_state(Ref,_,_,_,none,pending,_Owner)),
    rpc:deliver_promise_answer(Ref,success([ok],false)),
    yield(Ref,Answer),Answer==success([ok],false),assert_disposed(Ref,R),
    writeln('timeout releases the collector and preserves retry: ok').
reference_gone(Ref) :- rpc:promise_transaction(\+ rpc:promise_active(Ref)).
expect_gone(Ref) :-
    catch(yield(Ref,_),E,true),E=error(existence_error(promise,Ref),_).

% A second collector is rejected. Cancelling the first releases its claim;
% the ready answer remains retrievable, even if its queue wakeup was read.
lifecycle_collector_interruption :-
    make_ref(Ref),rpc:promise_transaction(rpc:new_promise_state(Ref,_)),
    thread_self(Parent),
    thread_create(user:lifecycle_waiter(Ref,Parent),Collector,[detached(true)]),
    await(user:has_collector(Ref),200),
    catch(yield(Ref,_,[timeout(0)]),E,true),
    E=error(permission_error(collect,promise,Ref),_),
    thread_cancel(Collector),await(user:thread_gone(Collector),200),
    rpc:deliver_promise_answer(Ref,success([retained],false)),
    % Simulate the interruption boundary after dequeueing a wakeup: the
    % stored answer, rather than the token, determines readiness.
    once(rpc:promise_state(Ref,Q,_,_,_,_,_Owner)),thread_get_message(Q,ready,[timeout(2)]),
    yield(Ref,A),A==success([retained],false),\+ queue_exists(Q),
    writeln('collector exclusion, interruption and answer retention: ok').
has_collector(Ref) :- rpc:promise_state(Ref,_,_,_,C,_,_Owner),C\==none.
lifecycle_waiter(Ref,Parent) :-
    catch(yield(Ref,A,[timeout(3)]),E,true),
    thread_send_message(Parent,wait_finished(Ref,A,E)).

lifecycle_waiting_disposal :-
    start_test_promise(60,300,Ref,R),thread_self(Parent),
    thread_create(user:lifecycle_waiter(Ref,Parent),C,[detached(true)]),
    await(user:has_collector(Ref),200),promise_cleanup(Ref),
    thread_get_message(Parent,wait_finished(Ref,_,E),[timeout(2)]),
    E=error(existence_error(promise,Ref),_),
    await(user:thread_gone(C),200),assert_disposed(Ref,R),
    % Exercise real timer-driven expiry with a blocked collector too.
    start_test_promise(60,0.1,Exp,ER),
    catch(yield(Exp,_,[timeout(2)]),EE,true),
    EE=error(existence_error(promise,Exp),_),assert_disposed(Exp,ER),
    writeln('cleanup and expiry wake waiting collectors before queue destruction: ok').

lifecycle_hard_cancel_cleanup :-
    start_test_promise(60,300,Ref,R),thread_self(Parent),
    thread_create(user:lifecycle_waiter(Ref,Parent),C,[detached(true)]),
    await(user:has_collector(Ref),200),
    lifecycle_step(cancel(C),thread_cancel(C)),
    lifecycle_step(cleanup(Ref),promise_cleanup(Ref)),
    lifecycle_step(collector_retirement(C),await(user:thread_gone(C),200)),
    lifecycle_step(disposal(Ref),assert_disposed(Ref,R)),
    writeln('disposal recovers a concurrently hard-cancelled collector: ok').

lifecycle_startup_rollback :-
    make_ref(Ref),
    catch(rpc:start_promise_setup(Ref,user:partial_start(Ref,throw(rollback_error))),E,true),
    E==rollback_error,nb_getval(rollback_resources,R),assert_disposed(Ref,R),
    make_ref(FRef),
    \+ rpc:start_promise_setup(FRef,user:partial_start(FRef,fail)),
    nb_getval(rollback_resources,FR),assert_disposed(FRef,FR),
    writeln('partial startup failure and exception roll back resources: ok').
partial_start(Ref,Finish) :-
    once(rpc:promise_state(Ref,Q,none,none,none,pending,_Owner)),
    thread_create(rpc:promise_thread(Ref,sleep(60)),W,[detached(true)]),
    retract(rpc:promise_state(Ref,Q,none,none,none,pending,_Owner)),
    assertz(rpc:promise_state(Ref,Q,W,none,none,pending,_Owner)),
    nb_setval(rollback_resources,resources(Q,W,none)),
    call(Finish).

lifecycle_delivery_race :-
    forall(between(1,30,I),(lifecycle_stage(race_iteration(I)),user:delivery_cleanup_once)),
    writeln('late delivery and cleanup races leave no resources: ok').
delivery_cleanup_once :-
    lifecycle_stage(race_start),start_test_promise(0,300,Ref,R),
    lifecycle_stage(race_started(Ref,R)),lifecycle_step(cleanup(Ref),promise_cleanup(Ref)),
    lifecycle_stage(race_cleaned(Ref)),rpc:deliver_promise_answer(Ref,success([late],false)),
    lifecycle_stage(race_delivered(Ref)),assert_disposed(Ref,R).

rpc_lifecycle_live_test(Port) :-
    format(atom(URI),'http://localhost:~w',[Port]),
    stream_count(Before),
    promise(URI,(sleep(1),X=slow),Ref,[template(X)]),resources(Ref,R),
    await(user:more_streams_than(Before),200),
    promise_cleanup(Ref),assert_disposed(Ref,R),stream_count(Before),
    % Collection on the same node still works after stopping the local wait.
    promise(URI,Y=ok,Next,[template(Y)]),resources(Next,NR),
    yield(Next,Answer),Answer==success([ok],false),assert_disposed(Next,NR),
    format('HTTP worker cancellation closes its own stream on ~w: ok~n',[Port]).
stream_count(N) :- findall(S,stream_property(S,mode(_)),Streams),length(Streams,N).
more_streams_than(N) :- stream_count(Current),Current>N.
