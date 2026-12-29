% SPDX-License-Identifier: MIT

/** <module> Tests -- manual test suite for actors and toplevel_actors

This file is a flat, sequential test suite for actors.pl and
toplevel_actors.pl.  It is designed for Trealla Prolog, which does not
ship with a unit-test framework (plunit is absent).

## Running {#tests-running}

Run `TPL=/path/to/tpl ./tools/test.sh` from the repository root.  The
runner executes every unit-test group through `run_test_group/1` in fresh
Trealla processes, then runs the WebSocket vector
tests in another process. Fresh processes are intentional: detached-thread
cleanup and mailbox state must not leak between layers.

Each test predicate prints a one-line status message and succeeds on
pass, fails (or throws) on failure.  Tests are grouped:

  - t1-t10  exercise actors.pl primitives
  - t11-t18 exercise toplevel_actors.pl

## Tests: actors.pl (t1-t10) {#tests-actors}

  - t1  basic send and receive
  - t2  deferred messages (out-of-order receive)
  - t3  timeout(0) poll on an empty mailbox
  - t4  guarded receive clause (if/2)
  - t5  exit/2 and monitor notification
  - t6  exit/2 with arbitrary reason, monitor delivery
  - t7  named actor (register/2, whereis/2)
  - t8  parallel/1 -- all goals succeed
  - t9  parallel/1 -- one goal fails (overall failure)
  - t10 first_solution/2 -- race between slow and fast goal
  - t113 actors/1 returns a deterministic live-actor snapshot
  - t115 connection-scoped actors/1 hides internal relays and other shells
  - t124 send/2 is the canonical non-operator message API
  - t127-t130 enforce SWI-compatible one-sided receive and guard semantics
  - t132-t135 cover committed exit reasons and race-safe monitors
  - t140-t143 cover delayed send delivery, cancellation, and actor-scoped IDs
  - t144 exposes delayed send and cancellation through the actor sandbox
  - t145 copies the nested link tutorial without private-module re-entry
  - t146 preserves rewritten terminal output through `src_predicates/1`
  - t147 routes `time/1` wall-time reports through the actor terminal
  - t148 runs the tutorial's parallel sleeps concurrently
  - t149 copies and drives the hand-built toplevel session protocol
  - t150 constructs proof trees whose reflected clause bodies contain variables
  - t151 provides SWI-compatible `random_member/2` to submitted programs
  - t153 provides SWI-compatible `atom_string/2` and string-valued `src_text/1`
  - t154 exercises absolute `deadline/1` receives and timeout callbacks
  - t155 runs a guarded receive over the node-wide shared database in a child

## Tests: toplevel_actors.pl (t11-t18) {#tests-toplevel}

  - t11 findnsols/4 batching (two batches from a 5-element list)
  - t12 offset/2 built-in
  - t13 toplevel first batch (limit=3 from between(1,5,N))
  - t14 toplevel_next/1 fetches the second batch
  - t15 toplevel failure answer
  - t16 toplevel error answer
  - t17 toplevel_stop/1 followed by a fresh call in session mode
  - t18 session mode with two successive calls
  - t22 mid-stream limit change via toplevel_next/2
  - t123 nested toplevel input is routed to its protocol caller
  - t131 discards only control commands deferred before a new call
  - t136-t139 cover parallel templates, worker guards, and policies

## Tests: receive timeout (t19-t21) {#tests-timeout}

  - t19 timeout fires when no message arrives (positive timeout)
  - t20 message arrives before timeout (positive timeout)
  - t21 deferred-list pruning across many timed receives

## Tests: SWI parity (t23-t30) {#tests-parity}

  - t23 catch-all `_` receive clause binds default
  - t24 catch-all receive picks the deferred message
  - t25 backtracking through a failed timed receive
  - t26 whereis/2 returns undefined after exit
  - t27 toplevel output/1 delivers output/2 then success
  - t28 toplevel input/respond roundtrip
  - t29 toplevel_abort/1 unwinds a runaway goal
  - t30 parallel/1 propagates an exception

## Tests: terminal inheritance and references (t31-t33)

  - t31 descendants inherit a terminal target
  - t32 stream-originated terminal output keeps its provenance
  - t33 concurrent make_ref/1 calls produce distinct references

## Tests: private source namespaces (t34-t41)

  - t34 `src_text/1` loads an actor-private predicate
  - t35 `src_list/1` loads actor-private terms
  - t36 operator directives affect following source text
  - t37 `src_predicates/1` copies predicates from the caller
  - t38 conflicting private definitions do not cross-talk
  - t39 a toplevel evaluates calls in its private namespace
  - t40 actor termination removes loaded clauses and namespace bookkeeping
  - t41 source-preparation errors propagate without retaining a namespace
  - t114 node-wide shared source is visible, with local predicate shadowing
  - t116 private actor modules expose the complete toplevel actor API
  - t121 private-session if-then-else preserves committed failure semantics
  - t122 private-session forall/2 transforms nested built-ins and DCGs

## Tests: execution profiles (t42-t46)

  - t42 profile names, aliases, ordering, and route ceilings
  - t43 unavailable routes and protocol commands are rejected
  - t44 nested goals cannot smuggle stronger-profile operations
  - t45 RELATION permits only advertised patterns and conjunctions
  - t46 source-bearing spawn options obey profile policy

## Tests: sandbox and public source policy (t47-t56, t119-t120)

  - t47 sandbox modes and compatibility aliases normalize
  - t48 dangerous goals are denied while actor `writeln/1` is redirected
  - t49 unsafe source options, directives, and clause heads are denied
  - t50 checked source still loads and executes in a private actor namespace
  - t51 runtime-constructed meta-calls are guarded
  - t52 whitelist mode admits safe source-local calls and rejects unknown calls
  - t53 sandbox(off) preserves trusted-node behavior
  - t54 runtime-constructed asserted clauses are checked before mutation
  - t55 producer exceptions return to the HTTP worker instead of deadlocking
  - t56 the portable abolish/2 form stays scoped to the actor module
  - t119 sandboxed remote spawn requires an exact operator allowlist entry
  - t120 `between/3` is available to queries and submitted user programs,
    including SWI's unbounded `infinite` upper limit

## Tests: resource governance (t57-t62, t125-t126)

  - t57 node resource options normalize and client limits are clamped
  - t58 term, source, and WebSocket size ceilings reject oversized input
  - t59 the live-actor cap rejects excess work and reclaims the slot
  - t60 the HTTP solution producer reports execution-time exhaustion
  - t61 PTCP execution timeout returns an error and preserves the session
  - t62 PTCP idle timeout reclaims an inactive session normally
  - t125 native inference ceilings interrupt queries and preserve sessions
  - t126 native stack ceilings are passed to actor threads

## Tests: authentication and origin policy (t63-t68)

  - t63 authentication modes and compatibility aliases normalize
  - t64 private mode rejects an anonymous execution request
  - t65 a configured bearer token authenticates its principal
  - t66 trusted node headers work only across the private-network boundary
  - t67 development mode grants execution only to direct loopback peers
  - t68 WebSocket origins allow native, same-origin, and configured clients

## Tests: controlled source URI policy (t85-t88, t93-t94)

  - t85 remote source loading is denied by default
  - t86 source origins are normalized and validated exactly
  - t87 relative redirects are resolved without weakening origin checks
  - t88 HTTPS verifies by default and exposes an explicit unsafe opt-out
  - t93 default source egress admits public addresses and rejects special-use ranges
  - t94 source destinations are resolved once and may be explicitly pinned

## Tests: IP/CIDR and trusted-proxy policy (t89-t92)

  - t89 IPv4 CIDRs and exact IP addresses match and validate
  - t90 forwarded client addresses require an explicitly trusted proxy
  - t91 allowlist, blocklist, and precedence are enforced
  - t92 repeated rate-limit offenses trigger and clear a temporary ban

## Tests: node HTTP and lifecycle (t95-t97)

  - t95 stopping a node closes its listener and tracked client connections
  - t96 JSON calls and operational/maintenance routes match the SWI surface
  - t97 RPC forwards HTTP options while preserving paged backtracking

## Tests: per-principal governance (t69-t73)

  - t69 rate and concurrency options normalize
  - t70 rate buckets are principal-scoped and privileged transports are exempt
  - t71 anonymous HTTP and WebSocket identities do not share one global bucket
  - t72 in-flight call capacity is atomic and released by cleanup
  - t73 WebSocket actor capacity is released when ownership ends

## Tests: observability (t74-t79)

  - t74 observability options normalize
  - t75 request counters and bounded event retention work
  - t76 policy rejections are classified
  - t77 activity start/end state is reclaimed
  - t78 governance usage and the protected runtime payload are renderable
  - t79 Prometheus output and rotating JSONL audit logging work

## Tests: bearer-token lifecycle (t80-t84)

  - t80 portable SHA-256 and OS random bytes work
  - t81 issued secrets authenticate but are absent from token listings
  - t82 expiry and revocation invalidate credentials
  - t83 hashed token records survive an atomic save/load cycle
  - t84 managed tokens participate in normal request authentication
*/

:- use_module(runtime_text, [packed_string/1]).
:- use_module(toplevel_actors).
:- use_module('./actors.pl', [live_actor_count/1,spawn_runtime/3]).
:- use_module(parallel).
:- use_module(profile_policy).
:- use_module(sandbox_policy).
:- use_module(resource_policy).
:- use_module(auth_policy).
:- use_module(governance_policy).
:- use_module(observability).
:- use_module(crypto_portable).
:- use_module(node_tokens).
:- use_module(node).
:- use_module(rpc).
:- use_module(source_policy).
:- use_module(ip_policy).
:- use_module(library(sockets),
              [socket_server_open/3,socket_client_open/3]).


                /*******************************
                *        TEST GROUPS           *
                *******************************/

%!  run_test_group(+Group) is det.
%
%   Run one isolation-safe group.  tools/test.sh invokes each group in a
%   fresh Trealla process so completed detached actors, delayed messages, or
%   protocol state from one layer cannot affect another layer's tests.

run_test_group(actors) :-
    t1, t2, t3, t4, t5, t6, t7,
    t19, t20, t21, t23, t24, t25, t26,
    t31, t32, t33, t98, t113, t115, t124,
    t127, t128, t129, t130, t132, t133, t134, t135,
    t140, t141, t142, t143, t154, t155.
run_test_group(toplevel) :-
    t11, t12, t13, t14, t15, t16, t17, t18,
    t22, t27, t28, t29, t99, t100, t101, t111, t112, t123, t131, t152, flat_correlated_prompt_roundtrip.
run_test_group(parallel) :-
    t8, t9, t10, t30, t136, t137, t138, t139.
run_test_group(isolation) :-
    t34, t35, t36, t37, t38, t39, t40, t41, t102, t103, t104, t105, t106, t107, t109, t114, t116, t117, t121, t122.
run_test_group(profiles) :-
    t42, t43, t44, t45, t46.
run_test_group(sandbox) :-
    t47, t48, t49, t50, t51, t52, t53, t54, t55, t56, t119, t120,
    t144, t145, t146, t147, t148, t149, t150, t151, t153,
    reset_source_policy.
run_test_group(resources) :-
    t57, t58, t59, t60, t61, t62, t110, t125, t126,
    reset_resource_policy.
run_test_group(auth) :-
    t63, t64, t65, t66, t67, t68,
    reset_auth_policy,
    reset_ip_policy.
run_test_group(governance) :-
    t69, t70, t71, t72, t73,
    reset_governance_policy.
run_test_group(observability) :-
    t74, t75, t76, t77, t78, t79,
    reset_observability,
    reset_governance_policy.
run_test_group(tokens) :-
    t80, t81, t82, t83, t84,
    clear_all_tokens,
    clear_tokens_file,
    reset_auth_policy.
run_test_group(source_policy) :-
    t85, t86, t87, t88, t93, t94, t108,
    test_source_body,
    reset_source_policy.
run_test_group(ip_policy) :-
    t89, t90, t91, t92,
    reset_ip_policy.
run_test_group(lifecycle) :-
    t95, t96, t97.


                /*******************************
                *      actors.pl  (t1-t10)    *
                *******************************/

%!  t1 is det.
%
%   Basic send (`!`) and receive.  Sends `hello` to self and waits for
%   it.

t1 :-
    self(Me),
    Me ! hello,
    receive({hello -> true}),
    format("1. basic receive ok~n").

%!  t98 is det.
%
%   self/1 must expose exactly one answer even when Trealla's underlying
%   thread_self/1 leaves a choicepoint.

t98 :-
    findall(Pid, self(Pid), Pids),
    Pids = [Self],
    integer(Self), Self >= 1000000000, Self =< 9999999999,
    spawn((self(ChildSelf), Self ! child_identity(ChildSelf)), Child,
          [link(false)]),
    integer(Child), Child >= 1000000000, Child =< 9999999999,
    receive({child_identity(ChildSelf) -> true}),
    ChildSelf == Child,
    format("98. deterministic logical self and spawn identity ok~n").

%!  t2 is det.
%
%   Deferred message ordering.  Sends `first` then `second`, but waits
%   for `second` first.  Verifies that `first` is still in the
%   (deferred) mailbox and can be received next.

t2 :-
    self(Me),
    Me ! first,
    Me ! second,
    receive({second -> true}),
    receive({first -> true}),
    format("2. deferred ok~n").

%!  t3 is det.
%
%   timeout(0) non-blocking poll.  With an empty mailbox, receive/2
%   should return immediately via the on_timeout goal.

t3 :-
    ( receive({_ -> fail}, [timeout(0), on_timeout(true)])
    -> format("3. timeout(0) ok~n")
    ; format("3. timeout(0) FAIL~n"), fail ).

%!  t4 is det.
%
%   Guarded receive clause (`if`).  Sends val(1) then val(2); waits for
%   the one where the guard `X > 1` passes (val(2)), then collects the
%   deferred val(1).

t4 :-
    self(Me),
    Me ! val(1),
    Me ! val(2),
    receive({val(X) if X > 1 -> true}),
    X == 2,
    receive({val(Y) -> true}),
    Y == 1,
    format("4. guard ok (X=~w Y=~w)~n", [X, Y]).

%!  t5 is det.
%
%   exit/2 and monitor.  Spawns an actor that blocks in receive, kills
%   it with exit/2, and verifies the down/3 message arrives with the
%   expected reason.

t5 :-
    spawn(receive({stop -> true}), Pid, [monitor(true), link(false)]),
    exit(Pid, kill),
    receive({down(Pid, Pid, kill) -> true}),
    format("5. exit_monitor ok~n").

%!  t6 is det.
%
%   exit/2 with arbitrary reason.  Similar to t5 but verifies that the
%   reason atom is forwarded unchanged in the down/3 message.

t6 :-
    spawn(receive({_ -> true}), Pid, [monitor(true), link(false)]),
    exit(Pid, bye),
    receive({down(Pid, Pid, R) -> true}),
    format("6. exit_other (reason=~w) ok~n", [R]).

%!  t7 is det.
%
%   Named actors.  Spawns a ping responder, registers it as `pinger`,
%   sends a message by name, and receives the reply.

t7 :-
    spawn(receive({ping(From) -> From ! pong}), Pid, [link(false)]),
    register(pinger, Pid),
    self(Me),
    pinger ! ping(Me),
    receive({pong -> true}),
    format("7. register ok~n").

%!  t8 is det.
%
%   parallel/1 -- all three goals succeed (each sleeps 50 ms).
%   Verifies that parallel/1 returns success when all goals succeed.

t8 :-
    parallel([(_=a, sleep(0.05)),
              (_=b, sleep(0.05)),
              (_=c, sleep(0.05))]),
    format("8. parallel_ok ok~n").

%!  t9 is det.
%
%   parallel/1 -- one goal fails.  Verifies that parallel/1 fails when
%   any goal fails.

t9 :-
    ( parallel([(_=a, sleep(0.05)),
                (_=b, fail),
                (_=c, sleep(0.05))])
    -> format("9. parallel_fail FAIL~n"), fail
    ; format("9. parallel_fail ok~n") ).

%!  t10 is det.
%
%   first_solution/2 -- race between a slow (300 ms) and fast (50 ms)
%   goal.  Verifies that the fast goal wins.

t10 :-
    first_solution(X, [(sleep(0.3), X=slow), (sleep(0.05), X=fast)]),
    X == fast,
    format("10. first_solution ok (X=~w)~n", [X]).


                /*******************************
                *  toplevel_actors.pl (t11-t18)*
                *******************************/

%!  t11 is det.
%
%   findnsols/4 batching.  Collects all batches of size 3 from a
%   5-element list; expects [[a,b,c],[d,e]].

t11 :-
    findall(Batch, findnsols(3, X, member(X, [a,b,c,d,e]), Batch), Batches),
    Batches = [[a,b,c],[d,e]],
    format("11. findnsols batches ok~n").

%!  t12 is det.
%
%   offset/2 built-in.  Skips the first 2 solutions of member/2 and
%   collects the rest; expects [c,d,e].

t12 :-
    findall(X, offset(2, member(X, [a,b,c,d,e])), L),
    L = [c,d,e],
    format("12. offset ok~n").

%!  t13 is det.
%
%   Toplevel first batch.  Spawns a PTCP, calls between(1,5,N) with
%   limit=3, expects success([1,2,3], true) with More=true.

t13 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me)]),
    toplevel_call(Pid, between(1,5,N), [template(N), limit(3)]),
    receive({ success(Pid, Slice, true) -> true }),
    Slice = [1,2,3],
    format("13. toplevel first batch ok~n").

%!  t14 is det.
%
%   toplevel_next/1.  Fetches two successive batches from between(1,5,N)
%   with limit=3, verifying [1,2,3] then [4,5].

t14 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me)]),
    toplevel_call(Pid, between(1,5,N), [template(N), limit(3)]),
    receive({ success(Pid, S1, true) -> true }),
    toplevel_next(Pid),
    receive({ success(Pid, S2, false) -> true }),
    S1 = [1,2,3], S2 = [4,5],
    format("14. toplevel_next ok~n").

%!  t15 is det.
%
%   Toplevel failure.  Calls fail/0, expects failure(Pid).

t15 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me)]),
    toplevel_call(Pid, fail, []),
    receive({ failure(Pid) -> true }),
    format("15. toplevel failure ok~n").

%!  t16 is det.
%
%   Toplevel error.  Calls throw(oops), expects error(Pid, oops).

t16 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me)]),
    toplevel_call(Pid, throw(oops), []),
    receive({ error(Pid, oops) -> true }),
    format("16. toplevel error ok~n").

%!  t17 is det.
%
%   toplevel_stop/1 and session reuse.  Sends a partial paged query,
%   stops it before it finishes, then issues a fresh call to true/0 on
%   the same PTCP and verifies success.  Requires session(true).

t17 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)]),
    toplevel_call(Pid, member(X,[1,2,3,4]), [template(X), limit(2)]),
    receive({ success(Pid, _, true) -> true }),
    toplevel_stop(Pid),
    toplevel_call(Pid, true, []),
    receive({ success(Pid, _, false) -> true }),
    format("17. toplevel_stop+reuse ok~n").

%!  t18 is det.
%
%   Session multi-call.  Sends two independent calls to the same PTCP
%   in session mode and verifies both produce the expected results.

t18 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)]),
    toplevel_call(Pid, between(1,3,N), [template(N)]),
    receive({ success(Pid, [1,2,3], false) -> true }),
    toplevel_call(Pid, between(4,6,N2), [template(N2)]),
    receive({ success(Pid, [4,5,6], false) -> true }),
    format("18. session multi-call ok~n").

%!  t99 is det.
%
%   An exact one-solution page must not advertise a continuation merely
%   because its length equals limit(1). The child's self/1 identity is also
%   the PID returned by toplevel_spawn/2.

t99 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me)]),
    toplevel_call(Pid, self(Self), [template(Self), limit(1)]),
    receive({ success(Pid, [Self], false) -> true }),
    Self == Pid,
    format("99. exact-page self/1 is deterministic ok~n").

%!  t100 is det.
%
%   Paging must suspend before executing the next solution. This preserves
%   the observable order of side effects across a page boundary.

t100 :-
    drain_test_mailbox,
    self(Me),
    toplevel_spawn(Pid, [target(Me)]),
    Goal = (self(Self); terminal_output(hello, [target(Me)])),
    toplevel_call(Pid, Goal, [template(Self), limit(1)]),
    receive({ First -> true }),
    First = success(Pid, [Pid], true),
    toplevel_next(Pid),
    receive({ Second -> true }),
    Second = terminal_output(Pid, hello),
    receive({ Third -> true }),
    Third = success(Pid, [Unbound], false),
    var(Unbound),
    format("100. paging does not execute the next solution early~n").

drain_test_mailbox :-
    receive({ _ -> drain_test_mailbox }, [timeout(0)]).

%!  t101 is det.
%
%   flush/0 drains pending messages through the inherited terminal instead
%   of writing invisibly to the node process output.

t101 :-
    drain_test_mailbox,
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)]),
    toplevel_call(Pid, (Pid ! hello, Pid ! goodbye), []),
    receive({ success(Pid, _, false) -> true }),
    toplevel_call(Pid, flush, []),
    receive({ terminal_output(Pid, 'Shell got hello') -> true }),
    receive({ terminal_output(Pid, 'Shell got goodbye') -> true }),
    receive({ success(Pid, [flush], false) -> true }),
    exit(Pid, test_complete),
    format("101. flush output uses inherited terminal ok~n").


                /*******************************
                *  receive timeout (t19-t21)  *
                *******************************/

%!  t19 is det.
%
%   Positive timeout fires.  Wait 200 ms for a message that never
%   arrives; verify on_timeout runs and the elapsed wall time is at
%   least 150 ms (allowing for scheduler jitter).

t19 :-
    get_time(T0),
    receive({foo -> fail}, [timeout(0.2), on_timeout(true)]),
    get_time(T1),
    Dt is T1 - T0,
    Dt >= 0.15,
    Dt < 0.5,
    format("19. timeout fires (dt=~3f s) ok~n", [Dt]).

%!  t20 is det.
%
%   Message arrives before timeout.  Spawn a helper that sends `hello`
%   after 50 ms; receive with a 2-second timeout; verify the matching
%   path runs and returns quickly.

t20 :-
    self(Me),
    spawn((sleep(0.05), Me ! hello), _, [link(false)]),
    get_time(T0),
    receive({hello -> true}, [timeout(2.0), on_timeout(fail)]),
    get_time(T1),
    Dt is T1 - T0,
    Dt < 0.5,
    format("20. timed receive matched (dt=~3f s) ok~n", [Dt]).

%!  t21 is det.
%
%   Deferred-list pruning.  Run several timed receives back to back;
%   verify the deferred list does not accumulate stale sentinels.
%   (We can't directly inspect prune_stale's effect, but if pruning
%   were broken, repeated timed receives would slow down or
%   misbehave.)

t21 :-
    self(Me),
    forall(between(1, 5, _),
           ( spawn((sleep(0.02), Me ! tick), _, [link(false)]),
             receive({tick -> true}, [timeout(1.0)]) )),
    format("21. repeated timed receives ok~n").

%!  t154 is det.
%
%   deadline/1 accepts an absolute get_time/1 value. Verify both delivery
%   before a future deadline and immediate expiry of a past deadline.

t154 :-
    self(Me),
    spawn((sleep(0.02), Me ! before_deadline), _, [link(false)]),
    get_time(Now),
    Future is Now + 1.0,
    receive({before_deadline -> true},
            [deadline(Future),on_timeout(fail)]),
    get_time(BeforePast),
    Past is BeforePast - 0.01,
    receive({_ -> fail},
            [deadline(Past),on_timeout(Expired = true)]),
    Expired == true,
    get_time(AfterPast),
    Elapsed is AfterPast - BeforePast,
    Elapsed < 0.1,
    format("154. absolute receive deadline and expiry callback ok~n").

%!  t155 is det.
%
%   A nested actor goal containing a guarded receive must survive Trealla's
%   temporary-module boundary and resolve its guard against the shared DB.

t155 :-
    setup_call_cleanup(
        isolation:configure_shared_db(
            ['Deployment/shared_db_actor_common.pl']),
        ( self(Me),
          spawn(
              receive({
                  print(User, File0, ReplyTo)
                  if ( authorized(User),
                       owns(User, Printer0),
                       online(Printer0)
                     ) ->
                      ReplyTo ! routed(File0, Printer0)
              }),
              Child,
              [monitor(true),link(false)]),
          Child ! print(alice, report_pdf, Me),
          receive({routed(File, Printer) -> true;
                   down(Child, _, Reason) -> throw(t155_child_down(Reason))},
                  [timeout(1),on_timeout(throw(t155_route_timeout))]),
          File == report_pdf,
          Printer == printer2,
          receive({down(Child, _, true) -> true},
                  [timeout(1),on_timeout(throw(t155_down_timeout))]),
          format("155. guarded child receive uses shared database ok~n")
        ),
        isolation:clear_shared_db).


                /*******************************
                *  mid-stream limit (t22)     *
                *******************************/

%!  t22 is det.
%
%   Mid-stream limit change.  Issues a goal with limit=2 on a
%   7-element list, then on the second page asks for limit=4.
%   Expects [a,b] then [c,d,e,f] then [g].  Exercises the
%   page limit retained across backtracking.

t22 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me)]),
    toplevel_call(Pid, member(X, [a,b,c,d,e,f,g]),
                  [template(X), limit(2)]),
    receive({ success(Pid, S1, true) -> true }),
    toplevel_next(Pid, [limit(4)]),
    receive({ success(Pid, S2, true) -> true }),
    toplevel_next(Pid),
    receive({ success(Pid, S3, false) -> true }),
    S1 = [a,b], S2 = [c,d,e,f], S3 = [g],
    format("22. mid-stream limit change ok~n").


                /*******************************
                *      SWI parity (t23-t30)   *
                *******************************/

%!  t23 is det.
%
%   Catch-all clause in receive.  Sends a message that does not
%   match `foo(_)`; verifies the `_ -> X = baz` branch fires and
%   binds X to baz, then drains the genuinely matching message.
%   Mirrors SWI plunit `receive:receive2`.

t23 :-
    self(Me),
    Me ! not_matching,
    Me ! foo(bar),
    receive({ foo(X) -> true
            ; _       -> X = baz
            }),
    X == baz,
    receive({ foo(_) -> true }),
    format("23. catch-all receive ok~n").

%!  t24 is det.
%
%   Catch-all clause picks the only message available.
%   Mirrors SWI plunit `receive:receive10`.

t24 :-
    self(Me),
    Me ! done,
    receive({ Result -> true
            ; unreachable -> Result = wrong
            }),
    Result == done,
    format("24. catch-all picks message ok~n").

%!  t25 is det.
%
%   Backtracking through a failed timed receive.  The disjunction
%   first takes `true`; the outer receive with `on_timeout(fail)`
%   then fails (no `stop` queued), forcing backtrack into the
%   second disjunct which sends and receives `foo(stop)` and feeds
%   `stop` back to self.  The outer receive now succeeds.
%   Mirrors SWI plunit `receive:receive11`.

t25 :-
    self(Me),
    (   true
    ;   Me ! foo(stop),
        receive({ foo(X) -> Me ! X })
    ),
    receive({ stop -> true },
            [ timeout(0), on_timeout(fail) ]),
    format("25. backtracking receive ok~n").

%!  t26 is det.
%
%   whereis/2 returns `undefined` after the registered actor exits.
%   Mirrors SWI plunit `actors:actors3_register_2`.

t26 :-
    % This test is about registration cleanup, not asynchronous interruption
    % of a CPU-bound goal.  A mailbox wait gives the actor an unambiguous
    % blocking point for exit/2.  The separate t29 test covers interruption
    % of a runaway goal through toplevel_abort/1.
    spawn(receive({never -> true}), Pid, [monitor(true), link(false)]),
    register(test_w, Pid),
    whereis(test_w, Pid2),
    Pid2 == Pid,
    exit(Pid2, reason),
    receive({ down(Pid2, _Ref, reason) -> true }),
    whereis(test_w, undefined),
    unregister(test_w),
    format("26. whereis after exit ok~n").

%!  t27 is det.
%
%   Toplevel output/1.  Calling output(hello) inside the toplevel
%   actor sends an `output(Pid, hello)` message to the target, then
%   the goal succeeds and the success answer follows.
%   Mirrors SWI plunit `toplevels:shell_output_message`.

t27 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)]),
    toplevel_call(Pid, output(hello)),
    receive({ output(Pid, hello) -> true },
            [ timeout(1), on_timeout(fail) ]),
    receive({ success(Pid, [output(hello)], false) -> true },
            [ timeout(1), on_timeout(fail) ]),
    format("27. toplevel output ok~n").

%!  t28 is det.
%
%   Toplevel input/respond roundtrip.  The actor's input/2 sends a
%   `prompt(Pid, Ref, 'Input')` message and blocks; the test replies
%   with respond(Pid, Ref, hello); the goal succeeds with X = hello.
%   Mirrors SWI plunit `toplevels:shell_input_roundtrip`.

t28 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)]),
    toplevel_call(Pid, input('Input', _X)),
    receive({ prompt(Pid, Ref, 'Input') -> respond(Pid, Ref, hello) },
            [ timeout(1), on_timeout(fail) ]),
    receive({ success(Pid, [input('Input', hello)], false) -> true },
            [ timeout(1), on_timeout(fail) ]),
    format("28. toplevel input/respond ok~n").

%!  t123 is det.
%
%   A nested toplevel may inherit a browser terminal from its caller, but its
%   input prompt belongs to the actor using the PTCP protocol. The caller must
%   receive prompt/3 and be able to complete the goal with respond/3.

t123 :-
    self(Me),
    spawn(nested_input_sink(Me), Sink, [link(false)]),
    spawn(nested_input_owner(Me), Owner,
          [io_target(Sink),monitor(true),link(false)]),
    receive({ nested_input_prompt(Child, 'Input') -> true
            ; nested_input_diverted(Prompt) ->
                  throw(t123_prompt_diverted(Prompt))
            ; down(Owner, Owner, Reason) -> throw(t123_owner_down(Reason))
            }, [timeout(2),on_timeout(throw(t123_prompt_timeout))]),
    receive({ nested_input_success(Child,
                                   success(Child,
                                           [input('Input', hello)], false)) ->
                  true
            ; down(Owner, Owner, Reason2) -> throw(t123_owner_down(Reason2))
            }, [timeout(2),on_timeout(throw(t123_success_timeout))]),
    exit(Sink, test_complete),
    format("123. nested toplevel input targets its protocol caller ok~n").

t131 :-
    self(Me),
    toplevel_spawn(Pid,
                   [target(Me),session(true),monitor(true),link(false)]),
    toplevel_next(Pid),
    toplevel_call(Pid, member(X, [a,b,c]),
                  [template(X),limit(1),target(Me)]),
    toplevel_next(Pid),
    receive({success(Pid, First, true) -> true},
            [timeout(2),on_timeout(fail)]),
    receive({success(Pid, Second, true) -> true},
            [timeout(2),on_timeout(fail)]),
    First == [a],
    Second == [b],
    receive({success(Pid, Third, _) -> true},
            [timeout(0.05),on_timeout(Third = none)]),
    Third == none,
    toplevel_stop(Pid),
    toplevel_call(Pid, true, [template(done),target(Me)]),
    receive({success(Pid, [done], false) -> true},
            [timeout(2),on_timeout(fail)]),
    toplevel_halt(Pid, true),
    format("131. stale deferred commands are scoped to the prior call ok~n").

nested_input_sink(Parent) :-
    receive({Prompt -> Parent ! nested_input_diverted(Prompt)}).

nested_input_owner(Parent) :-
    toplevel_spawn(Child, [session(true),link(false)]),
    toplevel_call(Child, input('Input', X)),
    receive({prompt(Child, Ref, Prompt) ->
                 Parent ! nested_input_prompt(Child, Prompt),
                 respond(Child, Ref, hello)
            }, [timeout(1),on_timeout(throw(nested_input_prompt_timeout))]),
    receive({success(Child, [input('Input', X)], false) ->
                 Parent ! nested_input_success(
                              Child,
                              success(Child, [input('Input', X)], false))
            }, [timeout(1),on_timeout(throw(nested_input_success_timeout))]),
    toplevel_halt(Child, true).

%!  t29 is det.
%
%   toplevel_abort/1 unwinds a runaway goal.  Asserts a recursive
%   clause, starts an infinite loop on the toplevel, aborts, then
%   issues a fresh `true` call on the same (session-mode) actor and
%   verifies it succeeds.  Mirrors SWI plunit
%   `toplevels:shell_abort_nonterminating_goal`.

:- dynamic(t29_loop/0).

t29 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)]),
    %% SWI uses assert/1; Trealla's actor module only sees the
    %% ISO assertz/1 -- behaviour under test is the same.
    toplevel_call(Pid, assertz((t29_loop :- t29_loop))),
    receive({ success(Pid, _, false) -> true },
            [ timeout(1), on_timeout(fail) ]),
    toplevel_call(Pid, t29_loop),
    sleep(0.05),
    toplevel_abort(Pid),
    toplevel_call(Pid, true),
    receive({ success(Pid, [true], false) -> true },
            [ timeout(2), on_timeout(fail) ]),
    retractall(t29_loop),
    format("29. toplevel_abort ok~n").

%!  t30 is det.
%
%   parallel/1 propagates an exception.  One of the goals raises
%   a type error (sleep(a)); parallel/1 should re-throw it.
%   Mirrors SWI plunit `parallel:parallel_error`.

t30 :-
    catch(parallel([sleep(0.05), sleep(a), sleep(0.05)]),
          Error, true),
    nonvar(Error),
    format("30. parallel error ok~n").

%!  t31 is det.
%
%   A child inherits its parent's terminal target independently of its
%   immediate actor parent.

t31 :-
    self(Me),
    spawn(spawn(terminal_output(inherited), _, [link(false)]), Outer,
          [target(Me), monitor(true), link(false)]),
    receive({ terminal_output(_Child, inherited) -> true },
            [timeout(1), on_timeout(fail)]),
    receive({ down(Outer, Outer, true) -> true },
            [timeout(1), on_timeout(fail)]),
    format("31. inherited terminal target ok~n").

%!  t32 is det.
%
%   source(io) preserves the distinction between emulated stream output and
%   explicit terminal events.

t32 :-
    self(Me),
    spawn(terminal_output(text, [source(io)]), Pid,
          [target(Me), monitor(true), link(false)]),
    receive({ terminal_io_output(Pid, text) -> true },
            [timeout(1), on_timeout(fail)]),
    receive({ down(Pid, Pid, true) -> true },
            [timeout(1), on_timeout(fail)]),
    format("32. terminal I/O provenance ok~n").

%!  t33 is det.
%
%   make_ref/1 remains unique when called concurrently by many actors.

t33 :-
    self(Me),
    spawn_ref_makers(50, Me),
    collect_refs(50, Refs),
    sort(Refs, Unique),
    length(Unique, 50),
    forall(member(Ref, Refs),
           (integer(Ref), Ref >= 1000000000, Ref =< 9999999999)),
    format("33. concurrent unique refs ok~n").

%!  t113 is det.
%
%   actors/1 reports live actors, excludes an ordinary caller that merely
%   acquired a PID through self/1, and drops actors after exit cleanup.

t113 :-
    self(Self),
    spawn(receive({stop -> true}), Child, [monitor(true),link(false)]),
    actors(Alive),
    memberchk(Child, Alive),
    \+ memberchk(Self, Alive),
    Child ! stop,
    receive({down(Child, Child, true) -> true},
            [timeout(1),on_timeout(fail)]),
    actors(After),
    \+ memberchk(Child, After),
    format("113. live actor enumeration ok~n").

%!  t115 is det.
%
%   A scoped internal actor is a runtime implementation detail.  Its public
%   child inherits the scope and sees only public actors in that same scope.

t115 :-
    self(Self),
    actors:spawn_scoped(scoped_actor_probe(Self), Relay,
                        [monitor(true),link(false)],
                        ws_client(test_scope), internal),
    receive({scoped_actor_result(Child, Visible) -> true},
            [timeout(1),on_timeout(fail)]),
    Visible == [Child],
    actors(All),
    memberchk(Relay, All),
    memberchk(Child, All),
    Relay ! finish,
    receive({down(Relay, Relay, true) -> true},
            [timeout(1),on_timeout(fail)]),
    \+ actors:actor_public_namespace(Child, _),
    format("115. connection-scoped public actor enumeration ok~n").

scoped_actor_probe(Parent) :-
    spawn(receive({stop -> true}), Child, [monitor(true),link(false)]),
    actors(Visible),
    Parent ! scoped_actor_result(Child, Visible),
    receive({finish -> true}),
    Child ! stop,
    receive({down(Child, Child, true) -> true},
            [timeout(1),on_timeout(fail)]).

%!  t116 is det.
%
%   Goals running in an actor's private module can use the public toplevel
%   actor API, including source-bearing nested sessions and synchronous halt.

t116 :-
    self(Me),
    toplevel_spawn(Outer, [target(Me),session(true),link(false)]),
    Goal = ( toplevel_spawn(Child,
                            [session(true),monitor(true),
                             src_list([p(a),p(b)])]),
             toplevel_halt(Child, true)
           ),
    toplevel_call(Outer, Goal,
                  [template(Child),target(Me),limit(1)]),
    receive({success(Outer, [ChildPid], false) -> true},
            [timeout(2),on_timeout(fail)]),
    integer(ChildPid),
    toplevel_halt(Outer, true),
    format("116. private actor toplevel API surface ok~n").

%!  t117 is det.
%
%   Nested toplevel paging must not share its page accumulator with the
%   private shell that receives the answer. The receive catch-all binding is
%   the shell's only result row, matching the browser tutorial sequence.

t117 :-
    self(Me),
    toplevel_spawn(Shell,
                   [target(Me),session(true),link(false),
                    src_list([shell_marker])]),
    toplevel_call(Shell,
                  toplevel_spawn(Child,
                                 [session(true),monitor(true),
                                  src_list([p(a),p(b)])]),
                  [template(Child),limit(1)]),
    receive({success(Shell, [Child], false) -> true},
            [timeout(5),on_timeout(throw(t117_spawn_timeout))]),
    toplevel_call(Shell,
                  toplevel_call(Child, p(X), [template(X),limit(1)]),
                  [template(true),limit(1)]),
    receive({success(Shell, [true], false) -> true},
            [timeout(5),on_timeout(throw(t117_call_timeout))]),
    toplevel_call(Shell, receive({FirstAnswer -> true}),
                  [template(FirstAnswer),limit(1)]),
    receive({success(Shell, [FirstAnswer], false) -> true},
            [timeout(5),on_timeout(throw(t117_first_answer_timeout))]),
    FirstAnswer = success(Child, [a], true),
    Goal = (toplevel_next(Child), receive({Answer -> true})),
    toplevel_call(Shell, Goal, [template(Answer),limit(1)]),
    receive({success(Shell, [Answer], false) -> true},
            [timeout(5),on_timeout(throw(t117_next_timeout))]),
    Answer = success(Child, [b], false),
    toplevel_halt(Child, true),
    toplevel_halt(Shell, true),
    format("117. nested toplevel receive binding is isolated ok~n").

t121 :-
    self(Me),
    toplevel_spawn(Session, [target(Me),session(true),link(false)]),
    toplevel_call(Session, (true -> fail ; true), [target(Me)]),
    receive({failure(Session) -> true},
            [timeout(1),on_timeout(fail)]),
    toplevel_call(Session, (fail -> fail ; true), [target(Me)]),
    receive({success(Session, [_], false) -> true},
            [timeout(1),on_timeout(fail)]),
    toplevel_call(Session,
                  (Bound = timeout, (Bound == timeout -> fail ; true)),
                  [target(Me)]),
    receive({failure(Session) -> true},
            [timeout(1),on_timeout(fail)]),
    toplevel_call(Session, (member(X, [a,b]), !),
                  [template(X),target(Me),limit(1)]),
    receive({success(Session, [a], false) -> true},
            [timeout(1),on_timeout(fail)]),
    toplevel_halt(Session, true),
    format("121. private control commitment semantics ok~n").

t122 :-
    self(Me),
    Source = 's(_) --> [].\ns(X) --> [_], s(X).',
    toplevel_spawn(Session,
                   [target(Me),session(true),link(false),src_text(Source)]),
    Goal = forall((between(1, 3, N),
                   length(S, N),
                   phrase(s(_), S)),
                  Me ! forall_value(N)),
    toplevel_call(Session, Goal, [target(Me)]),
    receive({forall_value(1) -> true}, [timeout(1),on_timeout(fail)]),
    receive({forall_value(2) -> true}, [timeout(1),on_timeout(fail)]),
    receive({forall_value(3) -> true}, [timeout(1),on_timeout(fail)]),
    receive({success(Session, [_], false) -> true},
            [timeout(1),on_timeout(fail)]),
    toplevel_halt(Session, true),
    format("122. private forall transforms nested built-ins and DCGs ok~n").


                /*******************************
                *    SOURCE ISOLATION (34-41) *
                *******************************/

copied_source_value(copied).

t34 :-
    self(Me),
    spawn((private_value(X), Me ! isolated_text(X)), _,
          [src_text('private_value(text).'), link(false)]),
    receive({isolated_text(Value) -> true}),
    Value == text,
    format("34. src_text private predicate ok~n").

t35 :-
    self(Me),
    spawn((listed_value(X), phrase(private_word, [hello]),
           Me ! isolated_list(X)), _,
          [src_list([listed_value(list), (private_word --> [hello])]),
           link(false)]),
    receive({isolated_list(Value) -> true}),
    Value == list,
    format("35. src_list private predicate ok~n").

%!  t114 is det.
%
%   Node-wide shared source is visible in every actor, while a predicate in
%   actor-local source shadows (rather than extends) its shared counterpart.

t114 :-
    File = '/tmp/trealla-shared-db-test.pl',
    setup_call_cleanup(
        ( setup_call_cleanup(open(File, write, Out),
                             format(Out,
                                    'shared_value(node).~nshadowed(shared).~n',
                                    []),
                             close(Out)),
          isolation:configure_shared_db([File])
        ),
        ( self(Me),
          spawn((shared_value(Value), findall(X, shadowed(X), Values),
                 Me ! shared_result(Value, Values)), Child,
                [src_list([shadowed(local)]),monitor(true),link(false)]),
          receive({shared_result(node, [local]) -> true},
                  [timeout(1),on_timeout(fail)]),
          receive({down(Child, Child, true) -> true},
                  [timeout(1),on_timeout(fail)]),
          format("114. shared database visibility and local shadowing ok~n")
        ),
        ( isolation:clear_shared_db,
          catch(delete_file(File), _, true)
        )).

t36 :-
    self(Me),
    Source = ':- op(500, xfx, joins). joined(X) :- X = left joins right.',
    spawn((joined(X), Me ! isolated_operator(X)), _,
          [src_text(Source), link(false)]),
    receive({isolated_operator(Value) -> true}),
    Value == joins(left, right),
    format("36. source operator directive ok~n").

t37 :-
    self(Me),
    spawn((copied_source_value(X), Me ! isolated_copy(X)), _,
          [src_predicates([copied_source_value/1]), link(false)]),
    receive({isolated_copy(Value) -> true}),
    Value == copied,
    format("37. src_predicates copy ok~n").

t38 :-
    self(Me),
    spawn((private_value(X), Me ! isolated_peer(one, X)), _,
          [src_text('private_value(first).'), link(false)]),
    spawn((private_value(X), Me ! isolated_peer(two, X)), _,
          [src_text('private_value(second).'), link(false)]),
    receive({isolated_peer(one, First) -> true}),
    receive({isolated_peer(two, Second) -> true}),
    First == first,
    Second == second,
    format("38. private namespaces do not cross-talk ok~n").

t39 :-
    self(Me),
    toplevel_spawn(Pid, [target(Me), src_text('top_value(private).')]),
    toplevel_call(Pid, top_value(X), [template(X)]),
    receive({success(Pid, Values, false) -> true}),
    Values == [private],
    format("39. toplevel private source ok~n").

t40 :-
    self(Me),
    spawn((cleanup_value(_), Me ! cleanup_ready, receive({stop -> true})),
          Pid,
          [src_text('cleanup_value(present).'), monitor(true), link(false)]),
    receive({cleanup_ready -> true}),
    isolation:actor_module(Pid, Module),
    Pid ! stop,
    receive({down(Pid, Pid, true) -> true}),
    \+ isolation:actor_module(Pid, _),
    Goal = Module:cleanup_value(_),
    catch((call(Goal) -> Loaded = true ; Loaded = false), _, Loaded = false),
    Loaded == false,
    format("40. source namespace cleanup ok~n").

t41 :-
    findall(P-M, isolation:actor_module(P, M), Before),
    catch(spawn(true, _Pid,
                [src_list([(:- module(forbidden_source_module, []))]),
                 link(false)]),
          Error, true),
    nonvar(Error),
    findall(P-M, isolation:actor_module(P, M), After),
    Before == After,
    format("41. source preparation error cleanup ok~n").

%!  t102 is det.
%
%   Preserve the actor's private source module while executing a receive/1
%   body, including a forward call after an earlier message was deferred.

t102 :-
    Source = 'wait_hello :- receive({hello -> writeln(''Got hello.''), wait_goodbye}).\nwait_goodbye :- receive({goodbye -> writeln(''Got goodbye.'')}).',
    sandbox_prepare_spawn(blacklist, actor, actor_context, true,
                          [src_text(Source)], _, SourceOptions),
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)|SourceOptions]),
    Pid ! goodbye,
    Pid ! hello,
    toplevel_call(Pid, wait_hello, [target(Me)]),
    receive({ terminal_io_output(Pid, 'Got hello.') -> true
            ; error(Pid, Error1) -> throw(Error1)
            }, [timeout(2),on_timeout(throw(t102_hello_timeout))]),
    receive({ terminal_io_output(Pid, 'Got goodbye.') -> true
            ; error(Pid, Error2) -> throw(Error2)
            }, [timeout(2),on_timeout(throw(t102_goodbye_timeout))]),
    receive({ success(Pid, [wait_hello], false) -> true
            ; error(Pid, Error3) -> throw(Error3)
            }, [timeout(2),on_timeout(throw(t102_success_timeout))]),
    exit(Pid, test_complete),
    format("102. receive body keeps private source module ok~n").

%!  t103 is det.
%
%   Parse the actor `if` operator in submitted source and preserve the private
%   source module for an on_timeout/1 callback.

t103 :-
    Source = 'important(Messages) :- receive({Priority-Message if Priority > 10 -> Messages = [Message|MoreMessages], important(MoreMessages)}, [timeout(0), on_timeout(normal(Messages))]).\nnormal(Messages) :- receive({_-Message -> Messages = [Message|MoreMessages], normal(MoreMessages)}, [timeout(0), on_timeout(Messages = [])]).',
    sandbox_prepare_spawn(blacklist, actor, actor_context, true,
                          [src_text(Source)], _, SourceOptions),
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)|SourceOptions]),
    Pid ! (5-low),
    Pid ! (20-high),
    Pid ! (4-low2),
    Pid ! (30-high2),
    toplevel_call(Pid, important(Messages),
                  [template(Messages), target(Me)]),
    receive({ success(Pid, Values, false) -> true }),
    Values == [[high, high2, low, low2]],
    exit(Pid, test_complete),
    format("103. guarded source receive and timeout callback ok~n").

%!  t104 is det.
%
%   A sandbox-rewritten nested spawn must retain its sandbox_policy module
%   qualification when a source-bearing session executes the query in its
%   private module.

t104 :-
    sandbox_prepare_options(whitelist, actor, actor_context,
                            [src_text('tutorial_loaded.')], SourceOptions),
    self(Me),
    toplevel_spawn(Pid, [target(Me), session(true)|SourceOptions]),
    sandbox_prepare_spawn(whitelist, actor, actor_context,
                          (self(Self), register(shell, Self)), [],
                          RegisterGoal, RegisterOptions),
    toplevel_call(Pid, RegisterGoal,
                  [template(Self), target(Me)|RegisterOptions]),
    receive({ success(Pid, [_], false) -> true }),
    Send =.. [!, shell, goodbye],
    Spawn0 =.. [spawn, Send],
    sandbox_prepare_spawn(whitelist, actor, actor_context,
                          Spawn0, [], SpawnGoal, SpawnOptions),
    toplevel_call(Pid, SpawnGoal, [target(Me)|SpawnOptions]),
    receive({ success(Pid, _, false) -> true }),
    Receive0 = receive({goodbye -> true}, [timeout(0)]),
    sandbox_prepare_spawn(whitelist, actor, actor_context,
                          Receive0, [], ReceiveGoal, ReceiveOptions),
    toplevel_call(Pid, ReceiveGoal, [target(Me)|ReceiveOptions]),
    receive({ success(Pid, _, false) -> true }),
    unregister(shell),
    exit(Pid, test_complete),
    format("104. sandbox nested spawn keeps runtime module ok~n").

%!  t105 is det.
%
%   Runtime nested spawn resolves src_predicates/1 against the submitted
%   program in the source-bearing parent session.

t105 :-
    Source = 'count_server(Count0) :- receive({count(From) -> Count is Count0 + 1, From ! count(Count), count_server(Count); stop -> true}).',
    sandbox_prepare_options(whitelist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Session, [target(Me), session(true)|SourceOptions]),
    Spawn0 = spawn(count_server(0), Child,
                   [src_predicates([count_server/1]), monitor(true), link(false)]),
    sandbox_prepare_spawn(whitelist, actor, actor_context,
                          Spawn0, [], SpawnGoal, SpawnOptions),
    toplevel_call(Session, SpawnGoal,
                  [limit(1), template(Child), target(Me)|SpawnOptions]),
    receive({ success(Session, [Child], false) -> true
            ; error(Session, Error) -> throw(Error)
            }, [timeout(1), on_timeout(throw(t105_spawn_timeout))]),
    Child ! count(Me),
    receive({ count(1) -> true
            ; down(Child, Child, Reason) -> throw(t105_child_down(Reason))
            },
            [timeout(1), on_timeout(throw(t105_count_timeout))]),
    Child ! stop,
    exit(Session, test_complete),
    format("105. nested src_predicates copies private session source ok~n").

%!  t106 is det.
%
%   The non-stream format/1 and format/2 predicates in submitted source must
%   use actor terminal output, including from children created with
%   src_predicates/1.  This is the tutorial ping-pong program plus one
%   format/2 call; format/3 remains forbidden by the sandbox.

t106 :-
    Source = 'ping(0, Pong_Pid) :- Pong_Pid ! finished, format(''Ping finished.~n'').\nping(N, Pong_Pid) :- self(Self), Pong_Pid ! ping(Self), receive({pong -> format(''Ping received pong.~n'')}), N1 is N - 1, ping(N1, Pong_Pid).\npong :- receive({finished -> format(''Pong finished.~n''); ping(Ping_Pid) -> format(''Pong received ping.~n''), Ping_Pid ! pong, pong}).\nping_pong :- spawn(pong, Pong_Pid, [src_predicates([pong/0])]), spawn(ping(3, Pong_Pid), _, [src_predicates([ping/2])]).\ngreet(Name) :- format(''Hello ~w.~n'', [Name]).',
    sandbox_prepare_options(whitelist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Session, [target(Me), session(true)|SourceOptions]),
    toplevel_call(Session, ping_pong, [target(Me)]),
    receive({ success(Session, _, false) -> true
            ; error(Session, Error) -> throw(Error)
            }, [timeout(1), on_timeout(throw(t106_ping_timeout))]),
    collect_terminal_lines(8, PingLines),
    msort(PingLines, SortedPingLines),
    msort(['Ping finished.\n',
           'Ping received pong.\n', 'Ping received pong.\n',
           'Ping received pong.\n', 'Pong finished.\n',
           'Pong received ping.\n', 'Pong received ping.\n',
           'Pong received ping.\n'], ExpectedPingLines),
    SortedPingLines == ExpectedPingLines,
    toplevel_call(Session, greet(trealla), [target(Me)]),
    receive({ terminal_io_output(_, 'Hello trealla.\n') -> true },
            [timeout(1), on_timeout(throw(t106_greet_output_timeout))]),
    receive({ success(Session, _, false) -> true
            ; error(Session, GreetError) -> throw(GreetError)
            }, [timeout(1), on_timeout(throw(t106_greet_timeout))]),
    caught_sandbox(sandbox_prepare_goal(
        whitelist, actor, actor_context, format(user_output, '~w', [no]), _)),
    exit(Session, test_complete),
    format("106. sandboxed actor format output ok~n").

collect_terminal_lines(0, []) :- !.
collect_terminal_lines(N, [Text|Texts]) :-
    receive({ terminal_io_output(_, Text) -> true },
            [timeout(1), on_timeout(throw(t106_output_timeout(N)))]),
    Next is N - 1,
    collect_terminal_lines(Next, Texts).

%!  t107 is det.
%
%   Every private actor module imports the stateless RPC client, and the
%   sandbox admits rpc/2-3 as data-shipping operations just as SWI does.
%   Source options are combined into the src_text payload used by /call.

t107 :-
    sandbox_prepare_goal(whitelist, isobase, actor_context,
                         rpc('https://example.test', member(_, [a,b,c])),
                         Prepared),
    Prepared = rpc('https://example.test', member(_, [a,b,c])),
    isolation:execution_goal(rpc(URL, Goal), Qualified),
    Qualified = rpc:rpc(URL, Goal),
    isolation:load_options_text(
        user,
        [src_list([p(a),p(b)]),src_text('q(c).')],
        SourceText),
    sub_atom(SourceText, _, _, _, 'p(a).'),
    sub_atom(SourceText, _, _, _, 'p(b).'),
    sub_atom(SourceText, _, _, _, 'q(c).'),
    format("107. private sessions expose sandboxed rpc source options ok~n").

%!  t109 is det.
%
%   Source-level clause/2 is available to meta-interpreters, but is scoped to
%   predicates belonging to the submitted program.  Empty dynamic predicates
%   must fail normally so an expert system can fall through to its askable
%   rule.  Predicate export restores portable clause/2 rather than leaking the
%   Trealla runtime guard.

t109 :-
    Source = ':- dynamic tweets/1, has_feathers/1, cuddly/1, small/1, yellow/1.\nprove(true) :- !.\nprove((B, Bs)) :- !, prove(B), prove(Bs).\nprove(H) :- clause(H, B), prove(B).\nprove(A) :- askable(A, Q), writeln(Q), read(Answer), Answer == yes.\ngood_pet(X) :- bird(X), small(X).\ngood_pet(X) :- cuddly(X), yellow(X).\nbird(X) :- has_feathers(X), tweets(X).\naskable(tweets(_), ''Does it tweet?'').\naskable(small(_), ''Is it small?'').\naskable(cuddly(_), ''Is it cuddly?'').\naskable(has_feathers(_), ''Does it have feathers?'').\naskable(yellow(_), ''Is it yellow?'').',
    sandbox_prepare_options(blacklist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Session, [target(Me), session(true)|SourceOptions]),
    toplevel_call(Session, prove(good_pet(tweety)),
                  [template(ok), target(Me)]),
    answer_expert_prompts(Session, 5),
    receive({ success(Session, Values, More) ->
                  ( Values == [ok,ok], More == false -> true
                  ; throw(t109_unexpected_success(Values, More)) )
            ; error(Session, Error) -> throw(Error)
            }, [timeout(1), on_timeout(throw(t109_proof_timeout))]),
    isolation:actor_module(Session, Module),
    isolation:load_options_text(
        Module, [src_predicates([prove/1,has_feathers/1])], Text),
    sub_atom(Text, _, _, _, 'clause('),
    sub_atom(Text, _, _, _, 'dynamic has_feathers/1'),
    \+ sub_atom(Text, _, _, _, 'sandbox_clause'),
    sandbox_prepare_goal(blacklist, actor, actor_context,
                         clause(current_prolog_flag(_,_),_), BadGoal),
    toplevel_call(Session, BadGoal, [target(Me)]),
    receive({ error(Session,
                    error(permission_error(access,procedure,_),clause/2)) -> true
            }, [timeout(1), on_timeout(throw(t109_scope_timeout))]),
    exit(Session, test_complete),
    drain_test_mailbox,
    format("109. guarded application clause/2 supports meta-interpreters ok~n").

answer_expert_prompts(_, 0) :- !.
answer_expert_prompts(Session, N) :-
    receive({ prompt(Session, Ref, '|:') -> respond(Session, Ref, yes)
            ; error(Session, Error) -> throw(Error)
            ; failure(Session) -> throw(t109_unexpected_failure)
            }, [timeout(1), on_timeout(throw(t109_prompt_timeout(N)))]),
    Next is N - 1,
    answer_expert_prompts(Session, Next).

t111 :-
    format(atom(Rendered), '~p', [-2]),
    Rendered == '-2',
    GoalText = 'self(Self), Self ! number(-2), receive({ number(N) if N > 0 -> format("Positive number: ~p~n", [N]) ; number(N) if N =< 0 -> format("Non-positive number: ~p~n", [N]) })',
    format(atom(QueryText), '(~w)-([])', [GoalText]),
    read_term_from_atom(QueryText, Goal0-[], [variable_names(Bindings)]),
    sandbox_prepare_spawn(blacklist, actor, actor_context,
                          Goal0, [], Goal, Options),
    self(Me),
    toplevel_spawn(Session, [target(Me),session(true)|Options]),
    toplevel_call(Session, Goal,
                  [template(json_bindings(Bindings)),target(Me)]),
    receive({ terminal_io_output(Session, 'Non-positive number: -2\n') -> true
            ; error(Session, Error) -> throw(Error)
            }, [timeout(1),on_timeout(throw(t111_output_timeout))]),
    receive({ success(Session, _, false) -> true
            ; error(Session, Error2) -> throw(Error2)
            }, [timeout(1),on_timeout(throw(t111_success_timeout))]),
    exit(Session, test_complete),
    format("111. guarded receive supports SWI ~~p formatting ok~n").

t112 :-
    Goal0 = (spawn(sleep(0.05), Child),
             monitor(Child, Ref1),
             monitor(Child, Ref2),
             sleep(0.12),
             flush),
    sandbox_prepare_spawn(blacklist, actor, actor_context,
                          Goal0, [], Goal, Options),
    self(Me),
    toplevel_spawn(Session, [target(Me),session(true)|Options]),
    toplevel_call(Session, Goal,
                  [template(Child-Ref1-Ref2),target(Me)]),
    receive({ terminal_output(Session, First) -> true
            ; error(Session, Error) -> throw(Error)
            }, [timeout(1),on_timeout(throw(t112_first_flush_timeout))]),
    receive({ terminal_output(Session, Second) -> true
            ; error(Session, Error2) -> throw(Error2)
            }, [timeout(1),on_timeout(throw(t112_second_flush_timeout))]),
    sub_atom(First, _, _, _, 'down('),
    sub_atom(Second, _, _, _, 'down('),
    receive({ success(Session, [Child-Ref1-Ref2], false) -> true
            ; error(Session, Error3) -> throw(Error3)
            }, [timeout(1),on_timeout(throw(t112_success_timeout))]),
    Ref1 \== Ref2,
    exit(Session, test_complete),
    format("112. sandboxed sleep supports monitored child lifecycle ok~n").


                /*******************************
                *    PROFILES (t42-t46)       *
                *******************************/

t42 :-
    normalize_profile(stateless, isobase),
    normalize_profile(session, isotope),
    min_profile(actor, isotope, isotope),
    effective_profile_for_route(workbench, call, isobase),
    effective_profile_for_route(workbench, ws, workbench),
    profile_allows_route(relation, call),
    format("42. profile ordering and ceilings ok~n").

t43 :-
    caught_profile_violation(profile_check_route(isobase, ws),
                             isobase, route(ws)),
    caught_profile_violation(profile_check_command(isotope, spawn),
                             isotope, command(spawn)),
    profile_check_route(actor, ws),
    profile_check_command(actor, spawn),
    format("43. profile route and command rejection ok~n").

t44 :-
    profile_check_goal(isobase, member(_, [a,b])),
    caught_profile_violation(profile_check_goal(isobase,
                                                once(send(target, message))),
                             isobase, goal(send(target, message))),
    caught_profile_violation(profile_check_goal(isobase,
                                                (true, assertz(tmp_fact))),
                             isobase, goal(assertz(tmp_fact))),
    profile_check_goal(isotope, assertz(tmp_fact)),
    caught_profile_violation(profile_check_goal(isotope, make_ref(_)),
                             isotope, goal(make_ref(_))),
    profile_check_goal(actor, make_ref(_)),
    caught_profile_violation(profile_check_goal(isobase, respond(1,42,hello)),
                             isobase, goal(respond(1,42,hello))),
    caught_profile_violation(profile_check_goal(isotope, respond(1,42,hello)),
                             isotope, goal(respond(1,42,hello))),
    profile_check_goal(actor, respond(1,42,hello)),
    format("44. nested goal profile enforcement ok~n").

t45 :-
    normalize_relation_patterns([edge/2, status(ok)], Patterns),
    profile_check_goal(relation, (edge(a, X), status(ok)), Patterns),
    var(X),
    caught_procedure_error(profile_check_goal(relation, status(no), Patterns),
                           status/1),
    caught_procedure_error(profile_check_goal(relation, member(_, []), Patterns),
                           member/2),
    format("45. advertised relation allowlist ok~n").

t46 :-
    caught_profile_violation(
        profile_check_spawn_options(relation, [src_text('p.')]),
        relation, option(src_text('p.'))),
    caught_profile_violation(
        profile_check_spawn_options(isobase,
                                    [src_list([(p :- assertz(q))])]),
        isobase, goal(assertz(q))),
    profile_check_spawn_options(actor,
                                [src_list([(p :- send(target, message))])]),
    format("46. source option profile enforcement ok~n").


                /*******************************
                *     SANDBOX (t47-t56)       *
                *******************************/

t47 :-
    normalize_sandbox_mode(off, off),
    normalize_sandbox_mode(blacklist, blacklist),
    normalize_sandbox_mode(whitelist, whitelist),
    normalize_sandbox_mode(on, whitelist),
    normalize_sandbox_mode(demo, whitelist),
    normalize_sandbox_mode(strict, whitelist),
    format("47. sandbox mode normalization ok~n").

t48 :-
    sandbox_prepare_goal(blacklist, actor, user, writeln(hello), OutputGoal),
    OutputGoal = actors:terminal_output(hello, [source(io_line)]),
    sandbox_prepare_goal(whitelist, actor, user, writeln(hello), WhiteOutputGoal),
    WhiteOutputGoal = actors:terminal_output(hello, [source(io_line)]),
    CatchAll0 = receive({Message -> true}),
    sandbox_prepare_goal(whitelist, actor, user, CatchAll0, CatchAll),
    CatchAll = receive({RewrittenMessage -> true}),
    var(RewrittenMessage),
    RewrittenMessage == Message,
    caught_sandbox(sandbox_prepare_goal(blacklist, actor, user,
                                        writeln(user_output, hello), _)),
    caught_sandbox(sandbox_prepare_goal(blacklist, actor, user,
                                        open(secret, read, _), _)),
    forall(member(FrameGoal, ['$ws_open'(_,_,_,_), '$ws_read'(_,_,_,_),
                              '$wp_ws_read'(_,_,_,_,_),
                              '$ws_write'(_,_,_,_), '$ws_state'(_,_,_,_,_),
                              '$ws_linger'(_,_)]),
           caught_sandbox(sandbox_prepare_goal(blacklist, actor, user, FrameGoal, _))),
    caught_sandbox(sandbox_prepare_goal(blacklist, actor, user,
                                        catch(true, _, shell(command)), _)),
    caught_sandbox(sandbox_prepare_goal(blacklist, actor, user,
                                        user:member(_, []), _)),
    caught_sandbox(sandbox_prepare_goal(
        blacklist, actor, user,
        receive({go -> current_prolog_flag(version_data, _)}), _)),
    caught_sandbox(sandbox_prepare_goal(
        blacklist, actor, user, _Module:open(secret, read, _), _)),
    format("48. sandbox goal walker denial ok~n").

t49 :-
    caught_permission(sandbox_prepare_options(
        blacklist, actor, actor_context,
        [src_text(':- initialization(shell(command)).')], _)),
    caught_permission(sandbox_prepare_options(
        blacklist, actor, actor_context,
        [src_text('sandbox_spawn(a,b,c,d,e,f,g).')], _)),
    caught_sandbox(sandbox_prepare_options(
        blacklist, actor, actor_context,
        [src_list([(user:p :- true)])], _)),
    caught_permission(sandbox_prepare_options(
        blacklist, actor, actor_context, [src_uri('file:///etc/passwd')], _)),
    caught_permission(sandbox_prepare_options(
        blacklist, actor, actor_context, [src_predicates([secret/1])], _)),
    format("49. public source policy denial ok~n").

t50 :-
    self(Me),
    Goal0 = (sandbox_value(X), Me ! sandbox_source_value(X)),
    sandbox_prepare_spawn(blacklist, actor, actor_context, Goal0,
                          [src_text('sandbox_value(checked).')],
                          Goal, Options0),
    append(Options0, [link(false)], Options),
    spawn(Goal, _, Options),
    receive({sandbox_source_value(Value) -> true}),
    Value == checked,
    format("50. checked private source execution ok~n").

t51 :-
    Goal0 = (RuntimeGoal = current_prolog_flag(version_data, _),
             call(RuntimeGoal)),
    sandbox_prepare_goal(blacklist, isobase, user, Goal0, Goal),
    caught_sandbox(call(Goal)),
    format("51. runtime meta-call guard ok~n").

t52 :-
    self(Me),
    Goal0 = (whitelist_value(X), Me ! whitelist_source_value(X)),
    sandbox_prepare_spawn(
        whitelist, actor, actor_context, Goal0,
        [src_text('whitelist_value(X) :- member(X, [safe]).')],
        Goal, Options0),
    append(Options0, [link(false)], Options),
    spawn(Goal, _, Options),
    receive({whitelist_source_value(Value) -> true}),
    Value == safe,
    caught_sandbox(sandbox_prepare_goal(whitelist, actor, user,
                                        unknown_host_predicate, _)),
    format("52. conservative whitelist ok~n").

t53 :-
    Unsafe = open(trusted_file, read, _),
    sandbox_prepare_goal(off, actor, user, Unsafe, Same),
    Same = Unsafe,
    format("53. sandbox off compatibility ok~n").

t54 :-
    Goal0 = (Clause = (sandbox_asserted :-
                         current_prolog_flag(version_data, _)),
             assertz(Clause)),
    sandbox_prepare_goal(blacklist, isotope, user, Goal0, Goal),
    caught_sandbox(call(Goal)),
    \+ current_predicate(sandbox_asserted/0),
    format("54. runtime asserted-clause guard ok~n").

t55 :-
    catch((node:compute_answer(throw(producer_runtime_error), value,
                               0, 1, _), fail),
          producer_runtime_error,
          true),
    format("55. producer exception propagation ok~n").

t56 :-
    sandbox_prepare_goal(blacklist, isotope, user,
                         (assertz(sandbox_abolish_probe),
                          abolish(sandbox_abolish_probe, 0)),
                         Goal),
    call(Goal),
    \+ current_predicate(sandbox_abolish_probe/0),
    caught_sandbox(sandbox_prepare_goal(
        blacklist, isotope, user, abolish('$actor_call', 1), _)),
    format("56. scoped portable abolish/2 ok~n").

t119 :-
    configure_source_policy(
        [load_uri_allowed_origins(['https://n4.elfenbenstornet.se'])], _),
    sandbox_prepare_spawn(
        blacklist, actor, actor_context, true,
        [node('https://n4.elfenbenstornet.se')],
        true, [node('https://n4.elfenbenstornet.se')]),
    caught_sandbox(sandbox_prepare_spawn(
        blacklist, actor, actor_context, true,
        [node('https://n3.elfenbenstornet.se')], _, _)),
    format("119. sandbox remote-spawn origin allowlist ok~n").

t120 :-
    sandbox_prepare_goal(whitelist, isobase, user,
                         between(1, 3, QueryValue), QueryGoal),
    findall(QueryValue, call(QueryGoal), [1,2,3]),
    sandbox_prepare_goal(whitelist, isobase, user,
                         findnsols(5, InfiniteValue,
                                   between(3, infinite, InfiniteValue),
                                   InfiniteValues),
                         InfiniteGoal),
    call(InfiniteGoal),
    InfiniteValues == [3,4,5,6,7],
    sandbox_prepare_goal(whitelist, isobase, user,
                         between(3, infinite, 5), BoundTrue),
    call(BoundTrue),
    sandbox_prepare_goal(whitelist, isobase, user,
                         between(3, infinite, 2), BoundFalse),
    \+ call(BoundFalse),
    self(Me),
    Source = 'between_values(Values) :- findall(X, between(2, 4, X), Values). infinite_values(Values) :- findnsols(4, X, between(7, infinite, X), Values).',
    Goal0 = (between_values(Values), infinite_values(Unbounded),
             Me ! between_values(Values, Unbounded)),
    sandbox_prepare_spawn(whitelist, actor, actor_context, Goal0,
                          [src_text(Source)], Goal, Options0),
    append(Options0, [link(false)], Options),
    spawn(Goal, _, Options),
    receive({between_values(ProgramValues, ProgramUnbounded) -> true}),
    ProgramValues == [2,3,4],
    ProgramUnbounded == [7,8,9,10],
    format("120. between/3 supports finite and infinite sandbox bounds ok~n").

t124 :-
    self(Me),
    send(Me, native_send),
    receive({native_send -> true}),
    format("124. native send/2 actor API ok~n").

t140 :-
    self(Me),
    Id = delayed_cancel,
    send(Me, delayed(Id), [delay(0.15),id(Id)]),
    cancel(Id),
    receive({delayed(Id) -> fail},
            [timeout(0.25),on_timeout(true)]),
    format("140. cancel/1 withdraws a delayed send ok~n").

t141 :-
    self(Me),
    send(Me, delayed_value(ok), [delay(0.02)]),
    receive({delayed_value(Value) -> true},
            [timeout(1),on_timeout(fail)]),
    Value == ok,
    format("141. send/3 delivers after delay ok~n").

t142 :-
    self(Me),
    make_ref(Id),
    send(Me, delayed(one, Id), [delay(0.15),id(Id)]),
    send(Me, delayed(two, Id), [delay(0.15),id(Id)]),
    cancel(Id),
    receive({delayed(_, Id) -> fail},
            [timeout(0.25),on_timeout(true)]),
    format("142. cancel/1 withdraws every send sharing an id ok~n").

t143 :-
    self(Me),
    make_ref(Id),
    send(Me, own_delayed(Id), [delay(0.12),id(Id)]),
    spawn(( send(Me, foreign_delayed(Id), [delay(0.12),id(Id)]),
            send(Me, foreign_scheduled),
            receive({done -> true})
          ), Scheduler, [link(false)]),
    receive({foreign_scheduled -> true},
            [timeout(1),on_timeout(fail)]),
    cancel(Id),
    receive({foreign_delayed(Id) -> true},
            [timeout(1),on_timeout(fail)]),
    Scheduler ! done,
    receive({own_delayed(Id) -> fail},
            [timeout(0.08),on_timeout(true)]),
    format("143. delayed-send ids are scoped to their scheduling actor ok~n").

t144 :-
    self(Me),
    Goal0 = ( send(Me, sandbox_delayed, [delay(0.12),id(sandbox_delay)]),
              cancel(sandbox_delay)
            ),
    sandbox_prepare_goal(whitelist, actor, user, Goal0, Goal),
    call(Goal),
    receive({sandbox_delayed -> fail},
            [timeout(0.2),on_timeout(true)]),
    format("144. sandbox exposes send/3 and cancel/1 ok~n").

t145 :-
    Source = 'root(Owner) :- spawn(child(Owner), _, [src_predicates([child/1, grandchild/1])]), receive({}). child(Owner) :- spawn(grandchild(Owner), _, [src_predicates([grandchild/1])]), receive({}). grandchild(Owner) :- self(Pid), send(Owner, t145_tree_ready(Pid)), receive({}).',
    sandbox_prepare_options(blacklist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    setup_call_cleanup(
      toplevel_spawn(Session,
                     [target(Me),session(true),link(false)|SourceOptions]),
      t145_tree(Session, Me),
      toplevel_halt(Session, true)),
    format("145. nested link tutorial source copying and cascade ok~n").

t145_tree(Session, Me) :-
    Spawn0 = spawn(root(Me), Root,
                   [src_predicates([root/1,child/1,grandchild/1])]),
    sandbox_prepare_spawn(blacklist, actor, actor_context,
                          Spawn0, [], SpawnGoal, SpawnOptions),
    toplevel_call(Session, SpawnGoal,
                  [template(Root),target(Me),limit(1)|SpawnOptions]),
    receive({success(Session, [Root], false) -> true;
             error(Session, Error) -> throw(Error)},
            [timeout(2),on_timeout(throw(t145_spawn_timeout))]),
    % Root startup does not imply that its descendants have started. The
    % grandchild signals only after both source-copying generations complete.
    receive({t145_tree_ready(Grandchild) -> true},
            [timeout(2),on_timeout(throw(t145_tree_ready_timeout))]),
    toplevel_call(Session, actors(Alive),
                  [template(Alive),target(Me),limit(1)]),
    receive({success(Session, [FourAlive], false) -> true;
             error(Session, ActorError) -> throw(ActorError)},
            [timeout(2),on_timeout(throw(t145_actors_timeout))]),
    length(FourAlive, 4),
    % The actor list is a snapshot, not a wait for cascade completion. Observe
    % each fixture actor before exiting the root, then ask for a fresh list.
    with_mutex('$actor_registry',
        (findall(C, actors:link(Root,C), [Child]),
         findall(G, actors:link(Child,G), [Grandchild]))),
    t145_with_monitors([Root-RootRef,Child-ChildRef,Grandchild-GrandRef],
      (get_time(Now),Deadline is Now+2,
       exit(Root, die),
       sleep(0.1),
       receive({down(Root,RootRef,die) -> true},
               [deadline(Deadline),on_timeout(throw(t145_root_down_timeout))]),
       receive({down(Child,ChildRef,kill) -> true},
               [deadline(Deadline),on_timeout(throw(t145_child_down_timeout))]),
       receive({down(Grandchild,GrandRef,kill) -> true},
               [deadline(Deadline),on_timeout(throw(t145_grandchild_down_timeout))]))),
    toplevel_call(Session, actors(Remaining),
                  [template(Remaining),target(Me),limit(1)]),
    receive({success(Session, [[Session]], false) -> true;
             error(Session, CascadeError) -> throw(CascadeError)},
            [timeout(2),on_timeout(throw(t145_cascade_timeout))]).

% Nested scopes also retire earlier fixture refs if a later setup/body fails.
% No unrelated application monitor is withdrawn or flushed.
:- meta_predicate t145_with_monitors(+, 0).
t145_with_monitors([], Goal) :- call(Goal).
t145_with_monitors([Pid-Ref|Rest], Goal) :-
    setup_call_cleanup(monitor(Pid,Ref),
                       t145_with_monitors(Rest,Goal),
                       demonitor(Ref,[flush])).

t146 :-
    Source = 'alarm :- receive({ring -> writeln(''Alarm ringing!''), alarm; stop -> true}).',
    sandbox_prepare_options(blacklist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Session,
                   [target(Me),session(true),link(false)|SourceOptions]),
    Spawn0 = spawn(alarm, Alarm, [src_predicates([alarm/0])]),
    sandbox_prepare_spawn(blacklist, actor, actor_context,
                          Spawn0, [], SpawnGoal, SpawnOptions),
    toplevel_call(Session, SpawnGoal,
                  [template(Alarm),target(Me),limit(1)|SpawnOptions]),
    receive({success(Session, [Alarm], false) -> true;
             error(Session, Error) -> throw(Error)},
            [timeout(2),on_timeout(throw(t146_spawn_timeout))]),
    send(Alarm, ring, [delay(0.02),id(t146_alarm)]),
    receive({terminal_io_output(Alarm, 'Alarm ringing!') -> true},
            [timeout(2),on_timeout(throw(t146_output_timeout))]),
    Alarm ! stop,
    toplevel_halt(Session, true),
    format("146. copied sandbox terminal output remains callable ok~n").

t147 :-
    self(Me),
    sandbox_prepare_goal(blacklist, actor, actor_context,
                         time(sleep(0.05)), TimedGoal),
    get_time(Start),
    spawn(TimedGoal, Timed, [target(Me),monitor(true),link(false)]),
    receive({terminal_io_output(Timed, Report) -> true},
            [timeout(2),on_timeout(throw(t147_report_timeout))]),
    receive({down(Timed, _, true) -> true},
            [timeout(2),on_timeout(throw(t147_completion_timeout))]),
    get_time(Finish),
    Elapsed is Finish-Start,
    Elapsed >= 0.04,
    sub_atom(Report, _, _, _, 'seconds wall'),
    sub_atom(Report, _, _, _, 'seconds CPU'),
    get_time(ParallelStart),
    spawn(sandbox_policy:sandbox_sleep(0.1), Sleep1,
          [monitor(true),link(false)]),
    spawn(sandbox_policy:sandbox_sleep(0.3), Sleep2,
          [monitor(true),link(false)]),
    spawn(sandbox_policy:sandbox_sleep(0.2), Sleep3,
          [monitor(true),link(false)]),
    receive({down(Sleep1, _, true) -> true}, [timeout(1)]),
    receive({down(Sleep2, _, true) -> true}, [timeout(1)]),
    receive({down(Sleep3, _, true) -> true}, [timeout(1)]),
    get_time(ParallelFinish),
    ParallelElapsed is ParallelFinish-ParallelStart,
    ParallelElapsed >= 0.25,
    ParallelElapsed < 0.5,
    format("147. actor-aware time/1 and sleep/1 wall timing ok~n").

t148 :-
    Source = 'myparallel(Goals) :- maplist(par_solve, Goals, Pids), maplist(par_yield(Pids), Pids, Goals). par_solve(Goal, Pid) :- self(Self), spawn((call(Goal), Self ! Pid-Goal), Pid, [monitor(true)]). par_yield(Pids, Pid, Goal) :- receive({Pid-Goal -> receive({down(Pid, _, true) -> true}); down(_, _, false) -> tidy_up_all(Pids), fail; down(_, _, exception(E)) -> tidy_up_all(Pids), throw(E)}). tidy_up_all(Pids) :- maplist(tidy_up, Pids). tidy_up(Pid) :- demonitor(Pid), exit(Pid, kill).',
    sandbox_prepare_options(blacklist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Session,
                   [target(Me),session(true),link(false)|SourceOptions]),
    Query0 = time(myparallel([(X=a,sleep(0.1)),
                              (Y=b,sleep(0.3)),
                              (Z=c,sleep(0.2))])),
    sandbox_prepare_goal(blacklist, actor, actor_context, Query0, Query),
    get_time(Start),
    toplevel_call(Session, Query,
                  [template([X,Y,Z]),target(Me),limit(1)]),
    receive({terminal_io_output(Session, Report) -> true},
            [timeout(2),on_timeout(throw(t148_report_timeout))]),
    receive({success(Session, [[a,b,c]], false) -> true;
             error(Session, Error) -> throw(Error)},
            [timeout(2),on_timeout(throw(t148_result_timeout))]),
    get_time(Finish),
    Elapsed is Finish-Start,
    Elapsed >= 0.25,
    Elapsed < 0.6,
    sub_atom(Report, _, _, _, 'seconds wall'),
    toplevel_halt(Session, true),
    format("148. tutorial parallel sleeps run concurrently ok~n").

t149 :-
    Source = 'mytoplevel(Pid, Options) :- self(Self), spawn(session(Pid, Self), Pid, Options). session(Pid, Parent) :- receive({''$call''(Template, Goal) -> (call_cleanup(Goal, Det=true), (var(Det) -> Parent ! success(Pid, Template, true), receive({''$next'' -> fail; ''$stop'' -> true}), !; Parent ! success(Pid, Template, false)); Parent ! failure(Pid))}), session(Pid, Parent).',
    sandbox_prepare_options(blacklist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Shell,
                   [target(Me),session(true),link(false)|SourceOptions]),
    Spawn0 = mytoplevel(Child, [src_predicates([session/2])]),
    sandbox_prepare_goal(blacklist, actor, actor_context, Spawn0, Spawn),
    toplevel_call(Shell, Spawn,
                  [template(Child),target(Me),limit(1)]),
    receive({success(Shell, [Child], false) -> true;
             error(Shell, SpawnError) -> throw(SpawnError)},
            [timeout(2),on_timeout(throw(t149_spawn_timeout))]),
    Call0 = (Child ! '$call'(X, member(X, [a,b,c])),
             receive({First -> true})),
    sandbox_prepare_goal(blacklist, actor, actor_context, Call0, Call),
    toplevel_call(Shell, Call,
                  [template(First),target(Me),limit(1)]),
    receive({success(Shell, [success(Child,a,true)], false) -> true;
             error(Shell, CallError) -> throw(CallError)},
            [timeout(2),on_timeout(throw(t149_call_timeout))]),
    Next0 = (Child ! '$next', receive({Second -> true})),
    sandbox_prepare_goal(blacklist, actor, actor_context, Next0, Next),
    toplevel_call(Shell, Next,
                  [template(Second),target(Me),limit(1)]),
    receive({success(Shell, [success(Child,b,true)], false) -> true;
             error(Shell, NextError) -> throw(NextError)},
            [timeout(2),on_timeout(throw(t149_next_timeout))]),
    Child ! '$stop',
    exit(Child, normal),
    toplevel_halt(Shell, true),
    format("149. copied hand-built toplevel protocol ok~n").

t150 :-
    Source = ':- dynamic mortal/1, human/1. mortal(X) :- human(X). human(socrates). prove(true, true) :- !. prove((A,B), (ProofA,ProofB)) :- !, prove(A,ProofA), prove(B,ProofB). prove(A, A/Proof) :- clause(A,B), prove(B,Proof).',
    sandbox_prepare_options(blacklist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Session,
                   [target(Me),session(true),link(false)|SourceOptions]),
    Goal0 = prove(mortal(Who), Proof),
    sandbox_prepare_goal(blacklist, actor, actor_context, Goal0, Goal),
    toplevel_call(Session, Goal,
                  [template([Who,Proof]),target(Me),limit(1)]),
    receive({success(Session,
                     [[socrates,
                       mortal(socrates)/(human(socrates)/true)]],
                     false) -> true;
             error(Session, Error) -> throw(Error)},
            [timeout(2),on_timeout(throw(t150_proof_timeout))]),
    toplevel_halt(Session, true),
    format("150. variable-bearing reflected proof tree ok~n").

t151 :-
    Source = 'pick(Value) :- random_member(Value, [tweety,pingu]).',
    sandbox_prepare_options(blacklist, actor, actor_context,
                            [src_text(Source)], SourceOptions),
    self(Me),
    toplevel_spawn(Session,
                   [target(Me),session(true),link(false)|SourceOptions]),
    sandbox_prepare_goal(blacklist, actor, actor_context,
                         pick(Value), Goal),
    toplevel_call(Session, Goal,
                  [template(Value),target(Me),limit(1)]),
    receive({success(Session, [Picked], false) -> true;
             error(Session, Error) -> throw(Error)},
            [timeout(2),on_timeout(throw(t151_random_member_timeout))]),
    memberchk(Picked, [tweety,pingu]),
    toplevel_halt(Session, true),
    format("151. sandboxed random_member/2 compatibility ok~n").

t152 :-
    self(Me),
    toplevel_spawn(Session,
                   [target(Me),session(true),link(false),
                    src_list([p(a),p(b),p(c)])]),
    toplevel_call(Session, p(X),
                  [template(X),limit(1),once(true)]),
    receive({success(Session, [a], false) -> true;
             error(Session, Error) -> throw(Error)},
            [timeout(2),on_timeout(throw(t152_once_timeout))]),
    toplevel_halt(Session, true),
    format("152. toplevel once(true) commits the first answer ok~n").

t153 :-
    format(string(Source), 'p(a). p(b).', []),
    packed_string(Source),
    isolation:load_options_text(user, [src_text(Source)], Text),
    Text == 'p(a). p(b).',
    sandbox_prepare_goal(blacklist, actor, actor_context,
                         atom_string(hello, Chars), ToChars),
    call(ToChars),
    Chars == [h,e,l,l,o],
    sandbox_prepare_goal(blacklist, actor, actor_context,
                         atom_string(Atom, [w,o,r,l,d]), FromChars),
    call(FromChars),
    Atom == world,
    format("153. atom_string/2 and string src_text compatibility ok~n").

t127 :-
    self(Me),
    Me ! offer(_),
    receive({offer(coffee) -> fail},
            [timeout(0),on_timeout(true)]),
    receive({offer(Value) -> true},
            [timeout(0),on_timeout(fail)]),
    var(Value),
    format("127. receive does not specialize message variables ok~n").

t128 :-
    self(Me),
    Me ! offer(_),
    Me ! ready,
    receive({ready -> true}, [timeout(0),on_timeout(fail)]),
    receive({offer(tea) -> fail}, [timeout(0),on_timeout(true)]),
    receive({offer(Value) -> true}, [timeout(0),on_timeout(fail)]),
    var(Value),
    format("128. deferred receive remains one-sided ok~n").

t129 :-
    self(Me),
    Ref = 4711,
    Me ! _-bogus,
    Me ! Ref-genuine,
    receive({Ref-Answer -> true}, [timeout(0),on_timeout(fail)]),
    Answer == genuine,
    receive({Variable-bogus -> true}, [timeout(0),on_timeout(fail)]),
    var(Variable),
    format("129. receive correlation reference cannot be forged ok~n").

t130 :-
    self(Me),
    Me ! guarded(_),
    catch(receive({guarded(Witness) if
                       (Witness = changed, throw('$abort_goal')) -> fail},
                  [timeout(0),on_timeout(fail)]),
          Caught, true),
    Caught == '$abort_goal',
    receive({guarded(Value) -> true}, [timeout(0),on_timeout(fail)]),
    var(Value),
    Me ! ordinary,
    receive({ordinary if throw(rejected_guard) -> fail;
             ordinary -> true},
            [timeout(0),on_timeout(fail)]),
    format("130. guard control propagation and rollback ok~n").

t132 :-
    spawn_runtime(call_cleanup(exit(first), exit(second)), Pid,
          [monitor(true),link(false),'$entry_context'(caller)]),
    receive({down(Pid, Pid, first) -> true},
            [timeout(2),on_timeout(fail)]),
    format("132. first committed exit reason wins ok~n").

t133 :-
    sandbox_prepare_goal(blacklist, actor, user,
                         catch(exit(first), _, true), Prepared),
    spawn_runtime(call(Prepared), Pid,
          [monitor(true),link(false),'$entry_context'(caller)]),
    receive({down(Pid, Pid, first) -> true},
            [timeout(2),on_timeout(fail)]),
    sandbox_prepare_goal(blacklist, actor, user,
                         catch(throw(ordinary), ordinary, true), Ordinary),
    spawn_runtime(call(Ordinary), Pid2,
          [monitor(true),link(false),'$entry_context'(caller)]),
    receive({down(Pid2, Pid2, true) -> true},
            [timeout(2),on_timeout(fail)]),
    format("133. application catch cannot consume runtime control ok~n").

t134 :-
    spawn(true, Pid, [monitor(true),link(false)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(2),on_timeout(fail)]),
    monitor(Pid, Ref),
    receive({down(Pid, Ref, no_process) -> true},
            [timeout(0),on_timeout(fail)]),
    format("134. monitoring a dead actor reports no_process ok~n").

t135 :-
    spawn(receive({finish -> true}), Pid, [link(false)]),
    monitor(Pid, Ref),
    demonitor(Ref, [flush]),
    Pid ! finish,
    sleep(0.02),
    receive({down(Pid, Ref, _) -> fail},
            [timeout(0),on_timeout(true)]),
    format("135. demonitor flush prevents late down delivery ok~n").


                /*******************************
                *  PARALLEL CONTRACT (t136+)  *
                *******************************/

t136 :-
    self(Me),
    spawn_runtime(( parallel([X=a,X=b])
          -> Me ! parallel_unexpected(X)
          ;  Me ! parallel_failed
          ), Worker, [monitor(true),link(false),'$entry_context'(caller)]),
    receive({parallel_failed -> true;
             parallel_unexpected(_) -> fail;
             down(Worker, _, Reason) -> throw(t136_worker_down(Reason))},
            [timeout(2),on_timeout(fail)]),
    parallel([Y=a,Y=a]),
    Y == a,
    format("136. parallel combines compatible templates and rejects conflicts ok~n").

t137 :-
    self(Me),
    Me ! down(unrelated, 42, false),
    parallel([true]),
    receive({down(unrelated, 42, false) -> true},
            [timeout(0),on_timeout(fail)]),
    format("137. parallel leaves unrelated monitor traffic untouched ok~n").

t138 :-
    first_solution(X, [fail,(X=continued)], [on_fail(continue)]),
    X == continued,
    first_solution(Y, [throw(ignored),(sleep(0.02),Y=recovered)],
                   [on_error(continue)]),
    Y == recovered,
    \+ first_solution(_, [fail,sleep(0.1)], [on_fail(stop)]),
    format("138. first_solution failure and error policies ok~n").

t139 :-
    self(Me),
    spawn(private_parallel_run(Me),
          Pid,
          [src_text('private_parallel_value(ok). private_parallel_run(To) :- parallel([private_parallel_value(X)]), send(To,private_parallel(X)).'),monitor(true),link(false)]),
    receive({private_parallel(ok) -> true;
             down(Pid, Pid, Reason) -> throw(t139_worker_down(Reason))},
            [timeout(2),on_timeout(fail)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(2),on_timeout(fail)]),
    format("139. parallel preserves the private caller module ok~n").


                /*******************************
                *    RESOURCES (t57-t62)       *
                *******************************/

t57 :-
    configure_resource_policy(
        [time_limit(2),idle_limit(3),max_actors(4)],
        Policy),
    policy_time_limit(Policy, 2),
    policy_idle_limit(Policy, 3),
    effective_time_limit(10, 2),
    effective_time_limit(1, 1),
    effective_solution_limit(20, 20),
    effective_solution_limit(2, 2),
    format("57. resource policy normalization and caller page sizes ok~n").

t58 :-
    configure_resource_policy(
        [max_term_text_bytes(4),max_source_text_bytes(8),
         max_ws_frame_bytes(6)], _),
    check_term_text_size(goal, 'abcd'),
    caught_resource(check_term_text_size(goal, 'abcde'), input_size),
    check_source_options_size([src_text(['1','2','\n','3'])]),
    caught_resource(check_source_options_size([src_text('123456789')]),
                    input_size),
    caught_resource(check_ws_frame_size('1234567'), input_size),
    resource_websocket_options([max_payload_length(99)], WSOptions),
    memberchk(max_payload_length(6), WSOptions),
    format("58. textual input ceilings ok~n").

t59 :-
    configure_resource_policy([max_actors(1)], _),
    spawn(receive({resource_stop -> true}), Pid,
          [monitor(true),link(false)]),
    caught_resource(spawn(true, _, [link(false)]), actors),
    Pid ! resource_stop,
    receive({down(Pid, Pid, true) -> true},
            [timeout(2),on_timeout(fail)]),
    live_actor_count(0),
    spawn(true, _, [link(false)]),
    format("59. live actor capacity and reclamation ok~n").

t60 :-
    configure_resource_policy([time_limit(0.05)], _),
    catch((node:compute_answer((repeat,fail), value, 0, 1, _), fail),
          error(resource_error(time), _),
          true),
    format("60. HTTP producer execution timeout ok~n").

t61 :-
    configure_resource_policy([time_limit(0.05),idle_limit(2)], _),
    self(Me),
    toplevel_spawn(Pid, [target(Me),session(true),link(false)]),
    toplevel_call(Pid, (repeat,fail), []),
    receive({TimeMessage ->
                TimeMessage = error(Pid, error(resource_error(time), _))},
            [timeout(2),on_timeout(fail)]),
    toplevel_call(Pid, true, [template(ok)]),
    receive({success(Pid, [ok], false) -> true},
            [timeout(2),on_timeout(fail)]),
    exit(Pid, resource_test_done),
    format("61. PTCP time limit preserves session ok~n").

t62 :-
    configure_resource_policy([time_limit(2),idle_limit(0.05)], _),
    self(Me),
    toplevel_spawn(Pid, [target(Me),session(true),monitor(true),link(false)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(2),on_timeout(fail)]),
    format("62. PTCP idle reclamation ok~n").

%!  t110 is det.
%
%   The execution alarm must be suspended while a pageable query waits in
%   state s3.  Otherwise a user pausing before requesting the next page gets
%   Trealla's internal time_limit_exceeded from inside thread_get_message/3.

t110 :-
    configure_resource_policy([time_limit(0.05),idle_limit(0.3)], _),
    self(Me),
    toplevel_spawn(Pid,
                   [target(Me),session(true),monitor(true),link(false)]),
    toplevel_call(Pid, member(X,[a,b]), [template(X),limit(1)]),
    receive({success(Pid, [a], true) -> true},
            [timeout(1),on_timeout(fail)]),
    sleep(0.12),
    toplevel_next(Pid),
    receive({success(Pid, [b], false) -> true},
            [timeout(1),on_timeout(fail)]),
    toplevel_call(Pid, member(Y,[c,d]), [template(Y),limit(1)]),
    receive({success(Pid, [c], true) -> true},
            [timeout(1),on_timeout(fail)]),
    receive({down(Pid, Pid, true) -> true},
            [timeout(1),on_timeout(fail)]),
    configure_resource_policy([time_limit(0.05),idle_limit(1)], _),
    node:compute_answer(member(H,[t110a,t110b]), H, 0, 1,
                        success([t110a], true)),
    sleep(0.12),
    node:compute_answer(member(I,[t110a,t110b]), I, 1, 1,
                        success([t110b], false)),
    format("110. paging suspends execution timers and retains idle limit ok~n").

t125 :-
    configure_resource_policy(
        [time_limit(2),idle_limit(2),inference_limit(500)], _),
    self(Me),
    toplevel_spawn(Pid, [target(Me),session(true),link(false)]),
    toplevel_call(Pid, (repeat,fail), []),
    receive({error(Pid, error(resource_error(inferences), _)) -> true},
            [timeout(2),on_timeout(fail)]),
    configure_resource_policy(
        [time_limit(2),idle_limit(2),inference_limit(unlimited)], _),
    toplevel_call(Pid, true, [template(ok)]),
    receive({success(Pid, [ok], false) -> true},
            [timeout(2),on_timeout(fail)]),
    exit(Pid, resource_test_done),
    format("125. native inference ceiling preserves session ok~n").

t126 :-
    configure_resource_policy([stack_limit(2000000)], _),
    spawn(stack_burn([]), Pid, [monitor(true),link(false)]),
    receive({down(Pid, Pid, exception(Error0)) -> true},
            [timeout(2),on_timeout(fail)]),
    normalize_resource_exception(Error0,
                                 error(resource_error(space), resource_policy)),
    format("126. native actor stack ceiling ok~n").

stack_burn(Acc) :-
    stack_burn([x|Acc]).


                /*******************************
                * AUTHENTICATION (t63-t68)     *
                *******************************/

t63 :-
    normalize_auth_mode(off, open),
    normalize_auth_mode(public, open),
    normalize_auth_mode(development, dev),
    normalize_auth_mode(private, private),
    configure_auth_policy([], _),
    current_auth_mode(open),
    format("63. authentication mode normalization ok~n").

t64 :-
    configure_auth_policy([auth(private)], _),
    request_principal('203.0.113.8':42000, [], Principal),
    Principal = anonymous([public_read]),
    caught_authentication(require_route_access(Principal, call), call),
    format("64. private anonymous execution denied ok~n").

t65 :-
    configure_auth_policy(
        [auth(private), bearer_token(alice, 'correct horse', [execute])], _),
    request_principal('203.0.113.8':42000,
                      [authorization-'Bearer correct horse'], Principal),
    principal_id(Principal, alice),
    principal_has_capability(Principal, execute),
    require_route_access(Principal, ws),
    request_principal('203.0.113.8':42000,
                      [authorization-'Bearer wrong'], Anonymous),
    caught_authentication(require_route_access(Anonymous, ws), ws),
    format("65. bearer principal authentication ok~n").

t66 :-
    Headers = ['x-web-prolog-user'-'node:trealla',
               'x-web-prolog-capabilities'-'execute,internal_transport'],
    configure_ip_policy([trusted_proxy_ranges(['192.168.0.0/16'])], _),
    configure_auth_policy([auth(private)], _),
    request_principal('192.168.1.20':42000, Headers, Trusted),
    principal_id(Trusted, 'node:trealla'),
    principal_has_capability(Trusted, internal_transport),
    require_route_access(Trusted, ws),
    request_principal('203.0.113.8':42000, Headers, Untrusted),
    caught_authentication(require_route_access(Untrusted, ws), ws),
    format("66. trusted transport header boundary ok~n").

t67 :-
    configure_auth_policy([auth(dev)], _),
    request_principal('127.0.0.1':42000, [], Local),
    principal_id(Local, dev),
    require_route_access(Local, call),
    request_principal('203.0.113.8':42000, [], Remote),
    caught_authentication(require_route_access(Remote, call), call),
    format("67. loopback-only development authentication ok~n").

t68 :-
    configure_auth_policy(
        [ws_allowed_origins(['https://portal.example'])], _),
    ws_require_allowed_origin('203.0.113.8':42000, []),
    ws_require_allowed_origin('203.0.113.8':42000,
                              [origin-'http://node.example:3060',
                               host-'node.example:3060']),
    ws_require_allowed_origin('203.0.113.8':42000,
                              [origin-'HTTPS://PORTAL.EXAMPLE/']),
    caught_origin(ws_require_allowed_origin(
        '203.0.113.8':42000,
        [origin-'https://evil.example',host-'node.example:3060'])),
    format("68. WebSocket origin policy ok~n").


                /*******************************
                * GOVERNANCE (t69-t73)         *
                *******************************/

t69 :-
    configure_governance_policy(
        [rate_window_seconds(10),max_call_requests_per_window(2),
         max_session_spawns_per_window(3),max_ws_commands_per_window(4),
         max_inflight_calls(5),max_ws_actors_per_principal(unlimited)],
        governance_policy(10,2,3,4,5,unlimited)),
    format("69. governance option normalization ok~n").

t70 :-
    configure_governance_policy([max_call_requests_per_window(1)], _),
    User = principal(alice, [execute]),
    enforce_call_request_rate_limit(User, alice),
    caught_rate_limit(enforce_call_request_rate_limit(User, alice),
                      alice, call_requests),
    enforce_call_request_rate_limit(User, bob),
    Admin = principal(root, [admin]),
    enforce_call_request_rate_limit(Admin, root),
    enforce_call_request_rate_limit(Admin, root),
    format("70. principal rate buckets and exemption ok~n").

t71 :-
    Anonymous = anonymous([public_read,execute]),
    quota_identity(Anonymous, '192.0.2.1':1000, http, HTTP1),
    quota_identity(Anonymous, '192.0.2.1':2000, http, HTTP1),
    quota_identity(Anonymous, '192.0.2.2':1000, http, HTTP2),
    HTTP1 \== HTTP2,
    quota_identity(Anonymous, ignored, websocket, WS1),
    quota_identity(Anonymous, ignored, websocket, WS2),
    WS1 \== WS2,
    format("71. anonymous quota identities ok~n").

t72 :-
    configure_governance_policy([max_inflight_calls(1)], _),
    User = principal(alice, [execute]),
    caught_capacity(
        with_inflight_call_limit(
            User, alice,
            with_inflight_call_limit(User, alice, true)),
        alice, inflight_calls),
    with_inflight_call_limit(User, alice, true),
    format("72. in-flight capacity cleanup ok~n").

t73 :-
    configure_governance_policy([max_ws_actors_per_principal(1)], _),
    User = principal(alice, [execute]),
    reserve_ws_actor_capacity(User, alice, First),
    commit_ws_actor_capacity(First, fake_pid_1),
    caught_capacity(reserve_ws_actor_capacity(User, alice, _),
                    alice, ws_actors),
    forget_ws_actor_owner(fake_pid_1),
    reserve_ws_actor_capacity(User, alice, Second),
    release_capacity_reservation(Second),
    format("73. WebSocket actor capacity cleanup ok~n").


                /*******************************
                * OBSERVABILITY (t74-t79)      *
                *******************************/

t74 :-
    configure_observability(
        [log_capacity(7),audit_log_file(off),max_audit_log_bytes(unlimited),
         max_audit_log_backups(2)],
        observability_config(7,off,unlimited,2)),
    configure_observability(
        [interaction_log_file(off),max_interaction_log_bytes(99),
         max_interaction_log_backups(3)],
        observability_config(500,off,99,3)),
    format("74. observability option normalization ok~n").

t75 :-
    configure_observability([log_capacity(2)], _),
    User = principal(alice, [execute]),
    observe_request(User, http, call, true),
    ( observe_request(User, http, call, fail) -> fail ; true ),
    catch(observe_request(User, http, call,
                          throw(error(test_error, observability_test))),
          error(test_error, observability_test), true),
    current_observability_snapshot(
        observability_snapshot(_, Counters, _, Events)),
    memberchk(requests_total-3, Counters),
    memberchk(errors_total-1, Counters),
    length(Events, 2),
    format("75. request counters and bounded retention ok~n").

t76 :-
    configure_observability([], _),
    User = principal(alice, [execute]),
    Error = error(rate_limit_exceeded(alice,call_requests,1,60), test),
    observe_rejection(User, http, call, Error),
    current_observability_snapshot(
        observability_snapshot(_, Counters, _, [Event])),
    memberchk(rejections_total-1, Counters),
    memberchk(rejection(rate_limit)-1, Counters),
    Event = event(_,_,rejection,denied,alice,http,call,0,_),
    format("76. rejection classification ok~n").

t77 :-
    configure_observability([], _),
    User = principal(alice, [execute]),
    observe_activity_start(ws_connection, fake_connection, User, websocket),
    current_observability_snapshot(
        observability_snapshot(_,_,[activity(ws_connection,fake_connection,
                                              alice,websocket,_)],_)),
    observe_activity_end(ws_connection, fake_connection, normal),
    current_observability_snapshot(observability_snapshot(_,_,[],_)),
    format("77. activity lifecycle observability ok~n").

t78 :-
    configure_governance_policy([max_call_requests_per_window(2)], _),
    configure_observability([], _),
    User = principal(alice, [execute]),
    enforce_call_request_rate_limit(User, alice),
    current_governance_usage(governance_usage(Rates, _)),
    memberchk(rate(call_request,alice,1,2), Rates),
    node_runtime_json(JSON),
    atom_chars(JSON, JSONChars), phrase(json:json_chars(_), JSONChars),
    sub_atom(JSON, _, _, _, '"governance"'),
    sub_atom(JSON, _, _, _, '"source_policy"'),
    sub_atom(JSON, _, _, _, '"activity_summary"'),
    sub_atom(JSON, _, _, _, '"rate_limits"'),
    format("78. governance runtime payload ok~n").

t79 :-
    actors:make_ref(Ref),
    format(atom(File), '/tmp/trealla-port-audit-~w.jsonl', [Ref]),
    format(atom(Backup), '~w.1', [File]),
    setup_call_cleanup(
        configure_observability(
            [audit_log_file(File),max_audit_log_bytes(1),
             max_audit_log_backups(1)], _),
        ( User = principal(alice, [execute]),
          observe_request(User, http, call, true),
          observe_request(User, http, call, true),
          exists_file(File), exists_file(Backup),
          node_metrics_text(Metrics),
          sub_atom(Metrics, _, _, _, 'web_prolog_requests_total 2') ),
        ( ( exists_file(File) -> delete_file(File) ; true ),
          ( exists_file(Backup) -> delete_file(Backup) ; true ) )),
    format("79. metrics and rotating JSONL audit log ok~n").


                /*******************************
                * TOKENS (t80-t84)             *
                *******************************/

t80 :-
    sha256_hex('',
        e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855),
    sha256_hex(abc,
        ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad),
    sha256_hex(abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq,
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1'),
    secure_random_bytes(24, Bytes), length(Bytes, 24),
    bytes_hex(Bytes, Hex), atom_length(Hex, 48),
    format("80. portable SHA-256 and native CSPRNG ok~n").

t81 :-
    clear_all_tokens, clear_tokens_file,
    issue_token(alice, [execute], [label(cli)], Token),
    atom_length(Token, 68),
    verify_bearer_token(Token, principal(alice,[execute])),
    current_tokens([token_info(Id,alice,[execute],_,0,Used,false,cli)]),
    Used > 0,
    atomic_list_concat([wp,Id,_], '_', Token),
    format("81. token issue and secret-free listing ok~n").

t82 :-
    clear_all_tokens,
    issue_token(alice, [execute], [expires_in(0.001)], Expiring),
    sleep(0.01),
    \+ verify_bearer_token(Expiring, _),
    issue_token(alice, [execute], [], Revocable),
    atomic_list_concat([wp,Id,_], '_', Revocable),
    revoke_token(Id),
    \+ verify_bearer_token(Revocable, _),
    format("82. token expiry and revocation ok~n").

t83 :-
    actors:make_ref(Ref),
    format(atom(File), '/tmp/trealla-port-tokens-~w.pl', [Ref]),
    atom_concat(File, '.tmp', Temporary),
    setup_call_cleanup(
        ( clear_all_tokens, set_tokens_file(File) ),
        ( issue_token(bob, [execute], [label(persistent)], Token),
          read_test_file(File, StoreText),
          \+ sub_atom(StoreText, _, _, _, Token),
          atomic_list_concat([wp,_,Secret], '_', Token),
          \+ sub_atom(StoreText, _, _, _, Secret),
          clear_all_tokens, load_tokens,
          verify_bearer_token(Token, principal(bob,[execute])),
          atomic_list_concat([wp,Id,_], '_', Token),
          revoke_token(Id), clear_all_tokens, load_tokens,
          \+ verify_bearer_token(Token, _) ),
        ( clear_all_tokens, clear_tokens_file,
          ( exists_file(File) -> delete_file(File) ; true ),
          ( exists_file(Temporary) -> delete_file(Temporary) ; true ) )),
    format("83. hashed token persistence ok~n").

t84 :-
    clear_all_tokens, clear_tokens_file,
    configure_auth_policy([auth(private)], _),
    issue_token(carol, [execute], [], Token),
    format(atom(Header), 'Bearer ~w', [Token]),
    request_principal('203.0.113.8':42000, [authorization-Header], Principal),
    Principal = principal(carol,[execute]),
    require_route_access(Principal, call),
    format("84. managed bearer authentication ok~n").


                /*******************************
                * SOURCE URI POLICY (85-88,93-94) *
                *******************************/

test_source_body :-
    Text = '012345678901234567890123456789ab',
    fixed_source(Text, 32, Body),
    source_policy:source_text_bytes(Body, Result), Result == Text,
    source_policy:source_text_bytes(Body, Text),
    \+ source_policy:source_text_bytes(Body, wrong),
    catch((source_policy:source_text_bytes(Body, 42), fail),
          error(type_error(atom,42),_), true),
    atom_concat(Text, 'é😀', Unicode),
    fixed_source(Unicode, 38, Encoded),
    source_policy:source_text_bytes(Encoded, Unicode),
    resource_policy:check_text_size(src_text, Unicode, 38),
    catch((resource_policy:check_text_size(src_text, Unicode, 37), fail),
          error(resource_error(input_size(src_text,38,37)),_), true),
    catch((resource_policy:check_text_size(src_text, [], 1), fail),
          error(resource_error(input_size(src_text,2,1)),_), true),
    fixed_source(Unicode, 37, Partial),
    catch((source_policy:source_text_bytes(Partial, _), fail),
          error(source_uri_protocol_error(invalid_utf8),_), true),
    catch((fixed_source(Text, 33, _), fail),
          error(source_uri_protocol_error(unexpected_eof),_), true),
    writeln('fixed source bodies, UTF-8 and byte limits ok').

fixed_source(Input, Length, Body) :-
    setup_call_cleanup(open_string(Input, Stream),
        ( set_stream(Stream, type(binary)),
          source_policy:read_fixed_body(Stream, Length, Body) ),
        close(Stream)).

t85 :-
    reset_source_policy,
    caught_source_permission(
        fetch_source_uri('http://127.0.0.1:9/source.pl', _), source_uri),
    format("85. remote source loading defaults to denied ok~n").

t86 :-
    normalize_source_origin('HTTP://Example.COM',
                            origin(http,'example.com',80)),
    normalize_source_origin('https://Example.COM:8443/',
                            origin(https,'example.com',8443)),
    caught_source_domain(
        normalize_source_origin('http://example.com/not-an-origin', _),
        source_origin),
    caught_source_domain(
        normalize_source_origin('http://example.com?query=not-origin', _),
        source_origin),
    configure_source_policy(
        [load_uri_allowed_origins(['http://example.com'])],
        source_policy([origin(http,'example.com',80)],10,5,false,public)),
    format("86. source origin normalization ok~n").

t87 :-
    resolve_redirect_uri('http://example.com/a/b/source.pl', '../next.pl',
                         'http://example.com/a/b/../next.pl'),
    resolve_redirect_uri('http://example.com/a/source.pl', '/safe.pl',
                         'http://example.com/safe.pl'),
    resolve_redirect_uri('https://example.com/a', '//cdn.example/x.pl',
                         'https://cdn.example/x.pl'),
    resolve_redirect_uri('http://example.com/a/source.pl?old=1', '?new=2',
                         'http://example.com/a/source.pl?new=2'),
    format("87. source redirect resolution ok~n").

t88 :-
    configure_source_policy(
        [load_uri_allowed_origins(['https://example.com'])],
        source_policy([origin(https,'example.com',443)],10,5,false,public)),
    source_policy:tls_verification_options(false, []),
    configure_source_policy(
        [load_uri_allowed_origins(['https://example.com']),
         allow_unverified_https(true),source_fetch_timeout(2),
         max_source_redirects(1)],
        source_policy([origin(https,'example.com',443)],2,1,true,public)),
    source_policy:tls_verification_options(true, [verify(false)]),
    format("88. HTTPS verification policy ok~n").

t93 :-
    source_address_allowed('8.8.8.8', public),
    source_address_allowed('2606:4700:4700::1111', public),
    \+ source_address_allowed('0.0.0.0', public),
    \+ source_address_allowed('10.2.3.4', public),
    \+ source_address_allowed('100.64.1.2', public),
    \+ source_address_allowed('127.0.0.1', public),
    \+ source_address_allowed('169.254.1.2', public),
    \+ source_address_allowed('172.16.1.2', public),
    \+ source_address_allowed('192.168.1.2', public),
    \+ source_address_allowed('224.0.0.1', public),
    \+ source_address_allowed('::1', public),
    \+ source_address_allowed('fd00::1', public),
    \+ source_address_allowed('fe80::1', public),
    format("93. public-only source egress policy ok~n").

t94 :-
    configure_source_policy(
        [load_uri_allowed_origins(['http://127.0.0.1:9'])], _),
    caught_source_permission(
        fetch_source_uri('http://127.0.0.1:9/source.pl', _),
        source_address),
    configure_source_policy(
        [load_uri_allowed_origins(['http://127.0.0.1:9']),
         load_uri_allowed_ip_ranges(['127.0.0.0/8','::1'])],
        source_policy([origin(http,'127.0.0.1',9)],10,5,false,
                      allowlist(['127.0.0.0/8','::1']))),
    resolve_source_host('http://127.0.0.1:9/source.pl', '127.0.0.1',
                        '127.0.0.1'),
    source_address_allowed('127.0.0.1',
                           allowlist(['127.0.0.0/8','::1'])),
    \+ source_address_allowed('8.8.8.8',
                              allowlist(['127.0.0.0/8','::1'])),
    caught_source_domain(
        configure_source_policy(
            [load_uri_allowed_ip_ranges(['999.1.2.3'])], _),
        load_uri_allowed_ip_ranges),
    format("94. resolved and pinned source destination policy ok~n").

t108 :-
    configure_source_policy(
        [load_uri_allowed_origins(['https://n2.example.test']),
         load_uri_origin_aliases(
             ['https://n2.example.test=http://wp_n2:3052'])], _),
    source_policy:source_origin_alias(
        https, 'n2.example.test', 443, http, wp_n2, 3052),
    caught_source_domain(
        configure_source_policy(
            [load_uri_origin_aliases(['not-an-alias'])], _),
        load_uri_origin_alias),
    format("108. explicit source-origin alias policy ok~n").


                /*******************************
                *   IP / CIDR POLICY (89-92)  *
                *******************************/

t89 :-
    ip_matches('192.168.4.9', '192.168.0.0/16'),
    ip_matches('203.0.113.7', '0.0.0.0/0'),
    \+ ip_matches('192.169.0.1', '192.168.0.0/16'),
    ip_matches('2001:db8::1', '2001:db8::1'),
    valid_ip_pattern('10.0.0.0/8'),
    valid_ip_pattern('::1'),
    caught_ip_domain(
        configure_ip_policy([ip_blocklist(['999.0.0.1'])], _),
        ip_blocklist),
    format("89. IP and IPv4 CIDR matching ok~n").

t90 :-
    configure_ip_policy([trusted_proxy_ranges(['10.0.0.0/8'])], _),
    Headers = ['x-forwarded-for'-'198.51.100.4, 203.0.113.9'],
    client_ip('198.51.100.20':4000, Headers, '198.51.100.20'),
    client_ip('10.2.3.4':4000, Headers, '203.0.113.9'),
    \+ peer_is_trusted_proxy('192.168.1.2':4000),
    configure_auth_policy([], _),
    ProxyHeaders = [origin-'https://node.example',host-'node.example',
                    'x-forwarded-proto'-https],
    ws_require_allowed_origin('10.2.3.4':4000, ProxyHeaders),
    caught_origin(ws_require_allowed_origin(
        '192.168.1.2':4000, ProxyHeaders)),
    format("90. explicit trusted-proxy client resolution ok~n").

t91 :-
    configure_ip_policy(
        [ip_allowlist(['203.0.113.0/24']),
         ip_blocklist(['203.0.113.9'])], _),
    require_ip_access('203.0.113.8':4000, [], '203.0.113.8'),
    caught_ip_access(require_ip_access('203.0.113.9':4000, [], _),
                     '203.0.113.9'),
    caught_ip_access(require_ip_access('198.51.100.1':4000, [], _),
                     '198.51.100.1'),
    format("91. IP allowlist and blocklist precedence ok~n").

t92 :-
    configure_ip_policy(
        [auto_ban_threshold(2),auto_ban_window_seconds(60),
         auto_ban_seconds(60)], _),
    record_ip_offense_address('198.51.100.7'),
    \+ ip_temp_banned('198.51.100.7'),
    record_ip_offense_address('198.51.100.7'),
    ip_temp_banned('198.51.100.7'),
    caught_ip_access(require_ip_access('198.51.100.7':4000, [], _),
                     '198.51.100.7'),
    clear_ip_bans,
    \+ ip_temp_banned('198.51.100.7'),
    format("92. rate-offense temporary IP ban ok~n").


                /*******************************
                *      NODE LIFECYCLE (95)     *
                *******************************/

t95 :-
    socket_server_open('127.0.0.1':Port, Probe, []), close(Probe),
    thread_create(node:node(Port, none, [bind_address('127.0.0.1')]),
                  Server, []),
    setup_call_cleanup(
        wait_node_running(Port, 2),
        ( socket_client_open('127.0.0.1':Port, Client, [type(binary)]),
          wait_node_connections(Port, 1, 2),
          stop_node(Port, [timeout(2)]),
          thread_join(Server, true),
          \+ node_running(Port),
          node_connection_count(Port, 0) ),
        ( catch(close(Client), _, true),
          ( catch(stop_node(Port, [timeout(0.5)]), _, fail) -> true ; true ),
          ( catch(thread_join(Server, _), _, fail) -> true ; true ) )),
    format("95. bounded node shutdown and connection cleanup ok~n").

t96 :-
    socket_server_open('127.0.0.1':Port, Probe, []), close(Probe),
    Options = [bind_address('127.0.0.1'),auth(private),
               node_url('https://trealla.example.test/'),
               tutorial_sections([actor]),
               description('  A Trealla\n   test node. '),
               ws_allowed_origins(['https://demo.example.test']),
               bearer_token(operator, 'admin-secret', [execute,admin])],
    thread_create(node:node(Port, none, Options), Server, []),
    setup_call_cleanup(
        wait_node_running(Port, 2),
        ( node_test_get(Port, '/healthz', [], Health),
          sub_atom(Health, 0, _, _, 'HTTP/1.1 200'),
          sub_atom(Health, _, _, _, '{"status":"ok"}'),
          node_test_get(Port, '/version', [], Version),
          sub_atom(Version, _, _, _, '"web_prolog":"trealla-port"'),
          sub_atom(Version, _, _, _, '"protocol":1'),
          node_test_get(Port, '/readyz', [], Ready),
          sub_atom(Ready, 0, _, _, 'HTTP/1.1 200'),
          CallPath = '/call?goal=member(X%2C%5Ba%2Cb%5D)&template=true&offset=0&limit=1&format=json',
          Auth = ['Authorization'-'Bearer admin-secret'],
          node_test_get(Port, CallPath, Auth, Call),
          sub_atom(Call, _, _, _,
                   '{"type":"success","data":[{"X":"a"}],"more":true}'),
          node_test_get(Port, '/call?goal=fail&format=json', Auth, Failure),
          sub_atom(Failure, _, _, _, '{"type":"failure"}'),
          node_test_get(Port, '/call?goal=unknown_predicate&format=json',
                        Auth, ErrorReply),
          sub_atom(ErrorReply, _, _, _, '{"type":"error"'),
          node_test_get(Port, '/node_info', [], Info),
          sub_atom(Info, _, _, _,
                   '"self_url":"https:\\/\\/trealla.example.test"'),
          sub_atom(Info, _, _, _, '"profile":"workbench"'),
          sub_atom(Info, _, _, _, '"principal_execution":false'),
          sub_atom(Info, _, _, _, '"self_contained":true'),
          sub_atom(Info, _, _, _, '"ws_allowed_origins":["https:\\/\\/demo.example.test"]'),
          sub_atom(Info, _, _, _, '"tutorial_sections":["actor"]'),
          sub_atom(Info, _, _, _, '"implementation":"Trealla Prolog"'),
          sub_atom(Info, _, _, _, '"version":"'),
          sub_atom(Info, _, _, _, '"description":"A Trealla test node."'),
          length(Long, 161), maplist(=(x), Long),
          catch((node:normalize_node_description(Long, _), fail),
                error(domain_error(node_description, _), _), true),
          node_test_post_json(Port, '/admin/maintenance', Auth,
                              '{"enabled":true}', Enabled),
          sub_atom(Enabled, _, _, _, '{"enabled":true}'),
          node_maintenance(Port, true),
          node_test_get(Port, '/readyz', [], Draining),
          sub_atom(Draining, 0, _, _, 'HTTP/1.1 503'),
          node_test_get(Port, CallPath, Auth, Rejected),
          sub_atom(Rejected, 0, _, _, 'HTTP/1.1 503'),
          node_test_post_json(Port, '/admin/maintenance', Auth,
                              '{"enabled":false}', Disabled),
          sub_atom(Disabled, _, _, _, '{"enabled":false}'),
          node_test_get(Port, '/readyz', [], ReadyAgain),
          sub_atom(ReadyAgain, 0, _, _, 'HTTP/1.1 200') ),
        ( ( catch(stop_node(Port, [timeout(2)]), _, fail) -> true ; true ),
          ( catch(thread_join(Server, _), _, fail) -> true ; true ) )),
    format("96. JSON and node operational routes ok~n").

t97 :-
    socket_server_open('127.0.0.1':Port, Probe, []), close(Probe),
    File = '/tmp/trealla-node-shared-db-test.pl',
    setup_call_cleanup(open(File, write, SharedOut),
                       format(SharedOut, 'node_shared_value(visible).~n', []),
                       close(SharedOut)),
    isolation:configure_shared_db([File]),
    Options = [bind_address('127.0.0.1'),auth(private),
               bearer_token(rpc_client, 'rpc-secret', [execute])],
    thread_create(node:node(Port, none, Options), Server, []),
    setup_call_cleanup(
        wait_node_running(Port, 2),
        ( format(atom(URI), 'http://127.0.0.1:~w', [Port]),
          findall(X,
                  rpc(URI, member(X,[a,b,c]),
                      [limit(1),timeout(2),
                       request_header('Authorization'='Bearer rpc-secret')]),
                  Xs),
          Xs == [a,b,c],
          findall(Value,
                  rpc(URI, node_shared_value(Value),
                      [timeout(2),
                       request_header('Authorization'='Bearer rpc-secret')]),
                  Values),
          Values == [visible],
          node_test_get(Port, '/node_info', [], DiscoveryInfo),
          sub_atom(DiscoveryInfo, _, _, _,
                   '"provides":["node_shared_value\\/1"]'),
          \+ sub_atom(DiscoveryInfo, _, _, _, '"description"') ),
        ( ( catch(stop_node(Port, [timeout(2)]), _, fail) -> true ; true ),
          ( catch(thread_join(Server, _), _, fail) -> true ; true ),
          isolation:clear_shared_db,
          catch(delete_file(File), _, true) )),
    format("97. RPC paging, options, and shared database ok~n").

node_test_get(Port, Path, Headers, Response) :-
    node_test_headers(Headers, HeaderText),
    format(atom(Request), 'GET ~w HTTP/1.1\r\nHost: localhost\r\n~wConnection: close\r\n\r\n',
           [Path, HeaderText]),
    node_test_request(Port, Request, Response).

node_test_post_json(Port, Path, Headers, Body, Response) :-
    node_test_headers(Headers, HeaderText),
    atom_codes(Body, BodyCodes), length(BodyCodes, Length),
    format(atom(Request),
           'POST ~w HTTP/1.1\r\nHost: localhost\r\n~wContent-Type: application/json\r\nContent-Length: ~w\r\nConnection: close\r\n\r\n~w',
           [Path, HeaderText, Length, Body]),
    node_test_request(Port, Request, Response).

node_test_headers([], '').
node_test_headers([Name-Value|Headers], Text) :-
    format(atom(Line), '~w: ~w\r\n', [Name, Value]),
    node_test_headers(Headers, Rest), atom_concat(Line, Rest, Text).

node_test_request(Port, Request, Response) :-
    setup_call_cleanup(
        socket_client_open('127.0.0.1':Port, Stream, [type(binary)]),
        ( atom_codes(Request, RequestBytes),
          node_test_write_bytes(Stream, RequestBytes), flush_output(Stream),
          read_test_bytes(Stream, ResponseBytes), atom_codes(Response, ResponseBytes) ),
        close(Stream)).

node_test_write_bytes(_, []).
node_test_write_bytes(Stream, [Byte|Bytes]) :-
    put_byte(Stream, Byte), node_test_write_bytes(Stream, Bytes).

wait_node_running(Port, Timeout) :-
    get_time(Now), Deadline is Now + Timeout,
    wait_node_running_until(Port, Deadline).

wait_node_running_until(Port, Deadline) :-
    ( node_running(Port) -> true
    ; get_time(Now), Now < Deadline,
      sleep(0.01), wait_node_running_until(Port, Deadline)
    ).

wait_node_connections(Port, Expected, Timeout) :-
    get_time(Now), Deadline is Now + Timeout,
    wait_node_connections_until(Port, Expected, Deadline).

wait_node_connections_until(Port, Expected, Deadline) :-
    node_connection_count(Port, Count),
    ( Count =:= Expected -> true
    ; get_time(Now), Now < Deadline,
      sleep(0.01), wait_node_connections_until(Port, Expected, Deadline)
    ).

read_test_file(File, Text) :-
    setup_call_cleanup(open(File, read, Stream, [type(binary)]),
                       read_test_bytes(Stream, Bytes), close(Stream)),
    atom_codes(Text, Bytes).

read_test_bytes(Stream, Bytes) :-
    get_byte(Stream, Byte),
    ( Byte =:= -1 -> Bytes = []
    ; Bytes = [Byte|Rest], read_test_bytes(Stream, Rest)
    ).

caught_resource(Goal, Category) :-
    catch((Goal, fail),
          error(resource_error(Resource), _),
          resource_category(Resource, Category)).

resource_category(actors, actors).
resource_category(input_size(_,_,_), input_size).

caught_authentication(Goal, Route) :-
    catch((Goal, fail),
          error(authentication_required(Route), _),
          true).

caught_rate_limit(Goal, Identity, Resource) :-
    catch((Goal, fail),
          error(rate_limit_exceeded(Identity, Resource, _, _), _),
          true).

caught_capacity(Goal, Identity, Resource) :-
    catch((Goal, fail),
          error(resource_limit_exceeded(Identity, Resource, _), _),
          true).

caught_origin(Goal) :-
    catch((Goal, fail),
          error(permission_error(open, websocket_origin, _), _),
          true).

caught_sandbox(Goal) :-
    catch((Goal, fail),
          error(permission_error(_, sandboxed, _), _),
          true).

caught_permission(Goal) :-
    catch((Goal, fail),
          error(permission_error(_, _, _), _),
          true).

caught_source_permission(Goal, Object) :-
    catch((Goal, fail),
          error(permission_error(load, Object, _), _),
          true).

caught_source_domain(Goal, Domain) :-
    catch((Goal, fail),
          error(domain_error(Domain, _), _),
          true).

caught_ip_domain(Goal, Domain) :-
    catch((Goal, fail),
          error(domain_error(Domain, _), _),
          true).

caught_ip_access(Goal, IP) :-
    catch((Goal, fail),
          error(permission_error(access, client_ip, IP), _),
          true).

caught_profile_violation(Goal, Profile, Subject) :-
    catch((Goal, fail),
          error(profile_violation(Profile, Subject), _),
          true).

caught_procedure_error(Goal, Procedure) :-
    catch((Goal, fail),
          error(existence_error(procedure, Procedure), _),
          true).

spawn_ref_makers(0, _) :- !.
spawn_ref_makers(N, Target) :-
    spawn((make_ref(Ref), Target ! made_ref(Ref)), _, [link(false)]),
    Next is N - 1,
    spawn_ref_makers(Next, Target).

collect_refs(0, []) :- !.
collect_refs(N, [Ref|Refs]) :-
    receive({ made_ref(Ref) -> true }, [timeout(2), on_timeout(fail)]),
    Next is N - 1,
    collect_refs(Next, Refs).


flat_correlated_prompt_roundtrip :-
    setup_call_cleanup(
        toplevel_spawn(Pid, [session(true)]),
        ( toplevel_call(Pid, input(prompt_ref(ref(999), question), First),
                        [template(First)]),
          receive({prompt(Pid, Ref1, prompt_ref(ref(999), question)) ->
                       respond(Pid, Ref1, first)},
                  [timeout(2), on_timeout(throw(missing_flat_prompt))]),
          receive({success(Pid, [first], false) -> true},
                  [timeout(2), on_timeout(throw(missing_first_reply))]),
          toplevel_call(Pid, input(next_question, Next), [template(Next)]),
          receive({prompt(Pid, Ref2, next_question) -> true},
                  [timeout(2), on_timeout(throw(missing_next_prompt))]),
          Ref1 \== Ref2,
          respond(Pid, Ref1, stale), respond(Pid, Ref2, fresh),
          receive({success(Pid, [fresh], false) -> true},
                  [timeout(2), on_timeout(throw(stale_reply_accepted))]) ),
        exit(Pid, cleanup)),
    format("Flat correlated prompt preserves literal data and rejects stale replies~n", []).
