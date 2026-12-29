% SPDX-License-Identifier: MIT
% Run in SWI after loading TRINITY_NODE_FILE. Exercise the actual native
% client's request, acknowledgement check and answer reader.
:- module(swi_rpc_interop, [check/1]).

check(URL) :-
    findall(X, rpc:rpc(URL, member(X,[a,b,c,d,e]), [limit(2),once(true)]), [a,b]),
    findall(X, rpc:rpc(URL, member(X,[a,b,c,d,e]), [limit(2),once(false)]), [a,b,c,d,e]),
    \+ rpc:rpc(URL, fail),
    once(rpc:rpc(URL, X = data(ab,[a,b],[97,98],'a"b','猫😀','$VAR'(1)))),
    X == data(ab,[a,b],[97,98],'a"b','猫😀','$VAR'(1)),
    once(rpc:rpc(URL, answer(Value), [src_text('answer("ab").')])),
    Value == [a,b],
    once(rpc:rpc(URL, Shared = pair(A,A,B))),
    Shared == pair(A,A,B), var(A), var(B), A \== B,
    expect_error(rpc:rpc(URL, throw(marker)), marker),
    expect_error(rpc:rpc(URL, halt), error(permission_error(call,sandboxed,halt),_)),
    % The string must be rejected before the first goal can throw.
    expect_error(rpc:rpc(URL, (throw(executed), _ = nested("ab"))),
                 error(representation_error(peer_string),_)),
    expect_error(rpc:rpc(URL, _ = ""), error(representation_error(peer_string),_)).

expect_error(Goal, Expected) :-
    catch((call(Goal), fail), Error, true),
    nonvar(Error), Error = Expected.
