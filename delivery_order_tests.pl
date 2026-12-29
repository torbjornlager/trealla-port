% SPDX-License-Identifier: MIT
:- module(delivery_order_tests,[run/0]).
:- use_module(delivery_order,[]).

run :-
    Headers=['x-web-prolog-delivery-stream'-'41'],
    delivery_order:open_stream(principal(peer,[execute]),Headers),
    \+ delivery_order:stream(_,_,_,_,_),
    open_peer(Headers),
    delivery_order:dispatched(relay,2),
    delivery_order:dispatched(relay,1),
    delivery_order:await_delivery(peer,41,2),
    delivery_order:await_delivery(other,41,100),
    delivery_order:await_delivery(peer,42,100),
    thread_create(delivery_order:await_delivery(peer,41,4),A,[]),
    wait_for_registration(4,2000),
    delivery_order:dispatched(unrelated,5),
    delivery_order:dispatched(relay,3),
    delivery_order:waiting(peer,41,4,_),
    delivery_order:dispatched(relay,5),
    thread_join(A,true),
    \+ delivery_order:waiting(_,_,_,_),
    thread_create(delivery_order:await_delivery(peer,41,6),B,[]),
    wait_for_registration(6,2000),
    delivery_order:close_stream,
    thread_join(B,true),
    \+ delivery_order:stream(_,_,_,_,_),
    \+ delivery_order:waiting(_,_,_,_),
    open_peer(['x-web-prolog-delivery-stream'-'42']),
    delivery_order:await_delivery(peer,41,6),
    delivery_order:close_stream,
    writeln('Peer ordering, scoped wakeup, disconnect and reconnect: ok').

open_peer(Headers) :-
    delivery_order:open_stream(principal(peer,[execute,internal_transport]),Headers),
    delivery_order:bind_relay(relay).

wait_for_registration(Id,N) :-
    ( delivery_order:waiting(peer,41,Id,_) -> true
    ; N>0, sleep(0.001), M is N-1,wait_for_registration(Id,M) ).
