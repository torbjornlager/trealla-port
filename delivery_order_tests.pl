% SPDX-License-Identifier: MIT
:- module(delivery_order_tests,[run/0]).
:- use_module(delivery_order,[]).
:- use_module(distribution, []).

run :-
    manager_publication,
    return_frames,
    return_paths,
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

return_paths :-
    open_peer(['x-web-prolog-delivery-stream'-'41','x-web-prolog-user'-'node:http://peer']),
    delivery_order:origin(_,relay,'http://peer'),
    delivery_order:open_writer(11),
    assertz(delivery_order:last_send(relay,7,11,3)),
    \+ delivery_order:take_return(other,7,_,_),
    thread_create(delivery_order:take_return(relay,7,73,3),T,[]),
    wait_for_writer(11,2000),
    delivery_order:ready_writer(11,73),
    thread_join(T,true),
    \+ delivery_order:take_return(relay,7,_,_),
    delivery_order:close_writer(11),
    delivery_order:open_writer(12),
    assertz(delivery_order:last_send(relay,8,12,4)),
    thread_create(delivery_order:take_return(relay,8,_,_),U,[]),
    wait_for_writer(12,2000),
    delivery_order:close_writer(12),
    thread_join(U,false),
    delivery_order:open_writer(13),
    delivery_order:ready_writer(13,legacy),
    assertz(delivery_order:last_send(relay,9,13,5)),
    \+ delivery_order:take_return(relay,9,_,_),
    delivery_order:close_writer(13),
    assertz(delivery_order:last_send(relay,10,13,6)),
    delivery_order:close_stream,
    \+ delivery_order:last_send(_,_,_,_),
    \+ delivery_order:origin(_,_,_),
    \+ delivery_order:pending(_,_),
    \+ delivery_order:destination(_,_).

wait_for_writer(W,N) :-
    ( delivery_order:pending(W,_) -> true
    ; N>0, sleep(0.001), M is N-1,wait_for_writer(W,M) ).

% Compare the complete frames including quoting, Unicode and service names.
return_frames :-
    forall(member(M,['',hello,'~a\\\"😀猫','line\n\tbreak','[foo(1),bar(2)]']),
           same_frames(M)),
    forall(between(1,127,N),(char_code(C,N),same_frames(C))).

same_frames(Message) :-
    forall(member(Pid,[7891234567,'a service']),
           same_envelopes(Pid,Message)).

same_envelopes(Pid,Message) :-
    distribution:return_frame(42,Pid,Message,Send),
    web_prolog:object([return_id-number(42),command-string_atom(send),
                       pid-json_pid(Pid),message-string_atom(Message)],JSON),
    web_prolog:json_atom(JSON,Expected),
    Send==Expected,
    web_prolog:return_down(9007199254740991,42,Pid,Pid,err(Message),Down),
    web_prolog:event_json(down(Pid,Pid,err(Message)),pairs(Fields)),
    web_prolog:json_atom(pairs([string("return_stream")-number(9007199254740991),
                                string("return_id")-number(42)|Fields]),Normal),
    Down==Normal.

% Exercise both first publication and concurrent immutable reads in a fresh VM.
manager_publication :-
    \+ distribution:manager_control_key(_),
    start_readers(12,Readers),
    forall(member(T,Readers),thread_send_message(T,start)),
    forall(member(T,Readers),thread_join(T,true)),
    findall(K,distribution:manager_control_key(K),[Key]),
    atom(Key), atom_length(Key,32).

start_readers(0,[]) :- !.
start_readers(N,[T|Rest]) :-
    thread_create(delivery_order_tests:read_key,T,[]),
    M is N-1, start_readers(M,Rest).

read_key :-
    thread_get_message(start),
    distribution:manager_key(First),
    forall(between(1,100,_),(distribution:manager_key(Next),First==Next)).
