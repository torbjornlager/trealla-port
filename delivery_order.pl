% SPDX-License-Identifier: MIT
:- module(delivery_order,[open_stream/2,bind_relay/1,close_stream/0,
                          dispatched/2,await_delivery/3,
                          open_writer/1,ready_writer/2,close_writer/1,
                          ordered_writer/1,enqueue/3,take_return/4]).

% The sending peer assigns increasing positions under its existing socket
% lock. The relay publishes a position only after dispatch. One record per
% authenticated inbound socket, no message history or process-global clock.
:- dynamic stream/5, waiting/4.
:- catch(mutex_create(_, [alias('$peer_delivery')]),
         error(permission_error(create,mutex,'$peer_delivery'),_),true).

open_stream(Principal,Headers) :-
    % This URL is a routing hint only. It never grants authority or opens
    % a connection. Delivery still requires an independent, ordinary send.
    ( memberchk('x-web-prolog-delivery-stream'-_,Headers),
      memberchk('x-web-prolog-user'-From,Headers),
      atom_concat('node:',Origin,From) ->
        thread_self(T), assertz(origin(T,none,Origin))
    ; true ),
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
    ( retract(origin(Reader,none,Origin)) ->
        assertz(origin(Reader,Relay,Origin))
    ; true ),
    with_mutex('$peer_delivery',
        (retract(stream(Reader,Node,Key,none,-1)) ->
            assertz(stream(Reader,Node,Key,Relay,-1))
        ; true)).

close_stream :-
    thread_self(Reader),
    with_mutex('$return_delivery',
        forall(retract(origin(Reader,Relay,_)),retractall(last_send(Relay,_,_,_)))),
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

% A Trealla actor returning to an SWI caller has two independent sockets.
% Give each ordered send a position in writer enqueue order. The actor's
% relay needs only its most recent position, scoped to this writer.
:- dynamic origin/3, last_send/4, destination/2, pending/2.

:- catch(mutex_create(_, [alias('$return_delivery')]),
         error(permission_error(create,mutex,'$return_delivery'),_),true).

ordered_writer(W) :- destination(W,K), integer(K).
open_writer(W) :- assertz(destination(W,opening)).
ready_writer(W,Key) :-
    with_mutex('$return_delivery',
        ( retract(destination(W,opening)) ->
            assertz(destination(W,Key)), wake_writer(W,Key)
        ; true )).
close_writer(W) :-
    with_mutex('$return_delivery',
        (retractall(destination(W,_)), wake_writer(W,closed))).
wake_writer(W,K) :-
    forall(retract(pending(W,Q)),thread_send_message(Q,K)).

enqueue(URL,Writer,JSON) :-
    nb_current('$actor_parent',Relay),
    origin(_,Relay,URL), actors:self(Pid),
    with_mutex('$return_delivery',
        ( origin(_,Relay,URL),
          flag('$return_position',Id,Id+1),
          actors:send(Writer,'$return_json'(Id,JSON)),
          retractall(last_send(Relay,Pid,_,_)),
          assertz(last_send(Relay,Pid,Writer,Id)) )).

take_return(Relay,Pid,Key,Id) :-
    with_mutex('$return_delivery',retract(last_send(Relay,Pid,Writer,Id))),
    ( destination(Writer,Ready), Ready \== opening -> Key=Ready
    ; setup_call_cleanup(message_queue_create(Q),
          ( with_mutex('$return_delivery',
               ( destination(Writer,K) ->
                   ( K==opening -> assertz(pending(Writer,Q)),Wait=true
                   ; Key=K,Wait=false )
               ; Key=closed,Wait=false )),
            ( Wait==false -> true
            ; thread_get_message(Q,Key,[timeout(30)]) -> true
            ; throw(error(timeout_error(peer_return,welcome),delivery_order)) ) ),
          with_mutex('$return_delivery',
             (retractall(pending(Writer,Q)),message_queue_destroy(Q)))) ),
    integer(Key).
