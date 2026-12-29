% SPDX-License-Identifier: MIT
:- module(delivery_order,[open_stream/2,bind_relay/1,close_stream/0,
                          dispatched/2,await_delivery/3]).

% The sending peer assigns increasing positions under its existing socket
% lock. The relay publishes a position only after dispatch. One record per
% authenticated inbound socket, no message history or process-global clock.
:- dynamic stream/5, waiting/4.
:- catch(mutex_create(_, [alias('$peer_delivery')]),
         error(permission_error(create,mutex,'$peer_delivery'),_),true).

open_stream(Principal,Headers) :-
    ( memberchk('x-web-prolog-delivery-stream'-Value,Headers),
      Principal=principal(Node,Capabilities),
      memberchk(internal_transport,Capabilities),
      catch(atom_number(Value,Key),_,fail),integer(Key),Key>0 ->
        thread_self(Reader),
        with_mutex('$peer_delivery',
            (stream(_,Node,Key,_,_) -> true
            ; assertz(stream(Reader,Node,Key,none,-1))))
    ; true ).

bind_relay(Relay) :-
    thread_self(Reader),
    with_mutex('$peer_delivery',
        (retract(stream(Reader,Node,Key,none,-1)) ->
            assertz(stream(Reader,Node,Key,Relay,-1))
        ; true)).

close_stream :-
    thread_self(Reader),
    with_mutex('$peer_delivery',
        (retract(stream(Reader,Node,Key,_,_)) ->
            wake(Node,Key,closed)
        ; true)).

dispatched(Relay,Id) :-
    with_mutex('$peer_delivery',
        (stream(Reader,Node,Key,Relay,Old),Id>Old ->
            retract(stream(Reader,Node,Key,Relay,Old)),
            assertz(stream(Reader,Node,Key,Relay,Id)),
            wake(Node,Key,Id)
        ; true)).

wake(Node,Key,Position) :-
    forall((waiting(Node,Key,Need,Q),(Position==closed -> true ; Need=<Position)),
           (retract(waiting(Node,Key,Need,Q)),thread_send_message(Q,ready))).

behind(Node,Key,Id) :- stream(_,Node,Key,_,Seen),Seen<Id.

await_delivery(Node,Key,Id) :-
    ( with_mutex('$peer_delivery',behind(Node,Key,Id)) ->
        setup_call_cleanup(message_queue_create(Q),
            ( with_mutex('$peer_delivery',
                (behind(Node,Key,Id) ->
                    assertz(waiting(Node,Key,Id,Q)),Wait=true
                ; Wait=false)),
              ( Wait==true -> await_position(Q) ; true ) ),
            with_mutex('$peer_delivery',
                (retractall(waiting(Node,Key,Id,Q)),message_queue_destroy(Q))))
    ; true ).

% Bound a broken peer just like a distributed I/O exchange. Never turn
% an unconfirmed position into a normal termination notification.
await_position(Q) :-
    ( thread_get_message(Q,ready,[timeout(30)]) -> true
    ; throw(error(timeout_error(peer_delivery,stream),delivery_order)) ).
