% SPDX-License-Identifier: MIT
:- module(websocket_framing_tests, [run/0]).
:- use_module('./websocket.pl').
:- use_module(library(sockets)).

run :-
    vectors(prolog),
    canonical_lengths(prolog),
    canonical_lengths(auto),
    ( predicate_property('$ws_open'(_,_,_,_), built_in) -> vectors(native) ; true ),
    ( predicate_property('$wp_ws_read'(_,_,_,_,_), built_in)
    -> canonical_lengths(native), pair(activation(native)), handoffs(auto)
    ; pair(activation(prolog)) ),
    ( predicate_property('$byte_length'(_,_), built_in)
    -> handoffs(prolog), pair(multiple_interruptions), pair(extended_takeover),
       pair(abandoned),
       rejected(prolog, client, 2, [129,3,65,66,67], [max_payload_length(8)])
    ; true ),
    writeln('WebSocket framing and message limits: ok').

handoffs(Mode) :-
    early_limit(Mode, [129,3], payload_too_large),
    early_limit(Mode, [1,2,65,66,128,1], message_limit(2)),
    early_limit(Mode, [138,3], payload_too_large),
    interrupted(Mode, [129,131,1,2,3,4,64,64,64], 'ABC'),
    % Three different masks, with one UTF-8 character crossing both boundaries.
    interrupted(Mode, [1,130,1,2,3,4,64,224, 0,129,255,0,1,2,125,
                        128,130,77,88,0,0,225,26], 'A€B'),
    pair(saved_limit(Mode, [1,3,65,66,67], [])),
    pair(saved_limit(Mode, [1,1,65,0,2,66,67,128], [])),
    pair(saved_limit(Mode, [1,3,65,66,67], [136,0])),
    pair(exact_limit(Mode)),
    pair(lower_limit(Mode, [1,3,65,66,67], message_limit(2))),
    pair(lower_limit(Mode, [129,3,65], payload_too_large)),
    pair(lower_limit(Mode, [1,2,65,66,128,2,67], message_limit(2))).

interrupted(Mode, Bytes, Text) :-
    length(Bytes, N), Last is N-1,
    forall(between(0, Last, I),
           (length(Prefix,I), append(Prefix,Rest,Bytes),
            pair(interrupt_read(Mode,Prefix,Rest,Text)))).

interrupt_read(Mode, Prefix, Rest, Text, A, B) :-
    ws_open(B, WS, [role(server),framing(Mode)]),
    write_wire(A, Prefix),
    cancel_reader(WS),
    write_wire(A, Rest),
    ws_receive(WS, text(Text)).

cancel_reader(WS) :-
    setup_call_cleanup(task_create(ws_receive(WS,_), Task),
        ( run_reader_tasks,
          catch(ws_receive(WS,_),
                error(permission_error(input,busy_stream,_),_), Busy=true),
          Busy == true ),
        ( task_cancel(Task), run_reader_tasks )).

% The completed fragments alone exceed the new limit. Leave the peer
% open. Neither a partial header nor a queued close may delay or mask it.
saved_limit(Mode, Prefix, Next, A, B) :-
    ws_open(B, WS, [role(client),framing(Mode)]),
    write_wire(A, Prefix), cancel_reader(WS),
    write_wire(A, Next), set_stream(B, timeout(1)),
    catch(ws_receive(WS, _, [max_payload_length(2)]),
          error(websocket_protocol_error(message_limit(2)), _), Hit=true),
    Hit == true,
    ws_close(WS, 1000, done).

% Equality still permits a control and an empty final continuation.
exact_limit(Mode, A, B) :-
    ws_open(B, WS, [role(client),framing(Mode)]),
    write_wire(A, [1,2,65,66]), cancel_reader(WS),
    write_wire(A, [137,1,42,128,0]),
    ws_receive(WS, text('AB'), [max_payload_length(2)]).

% The replacement must reject the pending size even if the body never arrives.
lower_limit(Mode, Prefix, Reason, A, B) :-
    ws_open(B, WS, [role(client),framing(Mode)]),
    write_wire(A, Prefix), cancel_reader(WS), close(A),
    catch(ws_receive(WS,_,[max_payload_length(2)]),
          error(websocket_protocol_error(E),_), Caught=E),
    Caught == Reason.

% Several takeovers on the same connection. Reply to the ping exactly once.
% The binary message and the next text frame arrive in the same socket write.
multiple_interruptions(A,B) :-
    ws_open(B, WS, [role(client),framing(prolog)]),
    write_wire(A, [2,2,0]), cancel_reader(WS),
    write_wire(A, [255,137,1,42,128]), cancel_reader(WS),
    write_wire(A, [2,128]), cancel_reader(WS),
    write_wire(A, [0,129,1,88]),
    ws_receive(WS, binary([0,255,128,0])), ws_receive(WS, text('X')),
    ws_send(WS,text('Z')),
    % Inspect the two masked headers directly to count pongs.
    get_byte(A,138), get_byte(A,129),
    read_string(A,5,_), get_byte(A,129).

% Interrupt the extended length, the mask and a payload spanning several
% input blocks. Every octet occurs, including NUL and non-UTF-8 values.
extended_takeover(A,B) :-
    ws_open(B, WS, [role(server),framing(prolog)]),
    write_wire(A, [130,254,12]), cancel_reader(WS),
    write_wire(A, [0,0,255]), cancel_reader(WS),
    findall(Byte, (between(0,3071,I), Byte is I mod 256), Bytes),
    websocket:mask_bytes(Bytes,[0,255,1,128],0,Wire),
    length(Prefix,2051), append(Prefix,Rest,Wire),
    write_wire(A, [1,128|Prefix]), cancel_reader(WS),
    write_wire(A, Rest),
    ws_receive(WS, binary(Bytes)).

abandoned(A,B) :-
    ws_open(B, WS, [role(client),framing(prolog)]),
    write_wire(A, [1,1,65,128,2,66]), cancel_reader(WS),
    ws_close(WS,1000,done),
    \+ websocket:ws_bytes(B,_), \+ websocket:ws_piece(B,_),
    \+ websocket:ws_fragment(B,_,_), \+ websocket:ws_reader(B).

run_reader_tasks :-
    ( task_recv(_, [any([]),timeout(0.01)]) -> true ; true ).

% Only the header of the offending frame is sent. A reader that waits for
% payload bytes would report unexpected_eof instead of the limit error.
early_limit(Mode, Bytes, Expected) :-
    catch(pair(read_wire(Mode, client, 16, Bytes, [max_payload_length(2)], _)),
          error(websocket_protocol_error(Reason), _), Caught = Reason),
    Caught == Expected.

% Each invalid frame is complete and otherwise valid. Reject even when
% the nonminimal header is hidden inside a fragmented message.
canonical_lengths(Mode) :-
    rejected(Mode, client, 16, [129,126,0,1,65], []),
    rejected(Mode, server, 16, [129,254,0,1,0,0,0,0,65], []),
    rejected(Mode, client, 16, [130,127,0,0,0,0,0,0,0,1,65], []),
    rejected(Mode, server, 16, [130,255,0,0,0,0,0,0,0,1,0,0,0,0,65], []),
    rejected(Mode, client, 16, [1,1,65,128,126,0,1,66], []),
    rejected(Mode, client, 16, [1,1,65,138,126,0,0,128,1,66], []),
    rejected(Mode, client, 16, [136,126,0,0], []).

vectors(Mode) :-
    pair(upgrade(Mode)),
    pair(exchange(Mode)),
    pair(empty_close(Mode)),
    pair(ping(Mode)),
    % UTF-8 spanning fragments with an interleaved pong.
    received(Mode, [1,1,226,138,0,128,2,130,172], text('€')),
    received(Mode, [130,3,0,128,255], binary([0,128,255])),
    received(Mode, [129,0], text('')),
    received(Mode, [130,0], binary([])),
    received(Mode, [136,0], close(1005,'')),
    received(Mode, [], end_of_file),
    rejected(Mode, server, 16, [129,1,65], []),
    rejected(Mode, client, 16, [129,2,192,128], []),
    rejected(Mode, client, 16, [136,1,0], []),
    rejected(Mode, client, 16, [136,2,3,237], []),
    rejected(Mode, client, 16, [128,1,65], []),
    rejected(Mode, client, 16, [129,2,65], []),
    rejected(Mode, client, 2, [129,3,65,66,67], []),
    rejected(Mode, client, 2, [1,2,65,66,128,1,67], []),
    rejected(Mode, client, 2, [138,3,0,0,0], []),
    % Count wire octets, including the two status bytes of a close.
    pair(read_wire(Mode, client, 16, [129,3,226,130,172], [max_payload_length(3)], text('€'))),
    pair(read_wire(Mode, client, 16, [136,5,3,232,226,130,172], [max_payload_length(5)], close(1000,'€'))),
    rejected(Mode, client, 16, [136,5,3,232,226,130,172], [max_payload_length(4)]),
    rejected(Mode, client, 16, [129,3,226,130,172], [max_payload_length(2)]),
    rejected(Mode, client, 16, [130,3,65,66,67], [max_payload_length(2)]).

% A real socket pair exercises both roles without using fixed ports.
pair(Goal) :-
    setup_call_cleanup(socket_server_open('127.0.0.1':Port, Listener, []),
        setup_call_cleanup(socket_client_open('127.0.0.1':Port, A, [type(binary)]),
            setup_call_cleanup(socket_server_accept(Listener, _, B, [type(binary)]),
                once(call(Goal, A, B)), catch(close(B), _, true)),
            catch(close(A), _, true)),
        socket_server_close(Listener)).

activation(Expected, A, _) :-
    ws_open(A, ws(A, client, State), [role(client),framing(auto),max_payload_length(7)]),
    ( Expected == native -> State == native(7) ; State == 7 ).

% Exercise the node's shared HTTP listener handoff, including its limit.
upgrade(Mode, A, B) :-
    Headers = [upgrade-websocket,connection-upgrade,
               'sec-websocket-version'-'13',
               'sec-websocket-key'-'dGhlIHNhbXBsZSBub25jZQ=='],
    ws_accept(B, Headers, ws(B, server, State), [framing(Mode),max_payload_length(2)]),
    ( Mode == native -> State == native(2) ; State == 2 ),
    write_wire(A, [129,131,0,0,0,0,65,66,67]),
    catch(ws_receive(ws(B,server,State), _),
          error(websocket_protocol_error(_), _), Rejected = true),
    Rejected == true.

exchange(Mode, A, B) :-
    ws_open(A, Client, [role(client),framing(Mode)]),
    ws_open(B, Server, [role(server),framing(Mode)]),
    ws_send(Client, text('héllo 😀')), ws_receive(Server, text('héllo 😀')),
    ws_send(Server, binary([0,128,255])), ws_receive(Client, binary([0,128,255])),
    ws_send(Client, close(1000, done)), ws_receive(Server, close(1000, done)),
    ws_reply_close(Server, 1000, done), ws_receive(Client, close(1000, done)).

empty_close(Mode, A, B) :-
    ws_open(B, Server, [role(server),framing(Mode)]),
    write_wire(A, [136,128,0,0,0,0]),
    ws_receive(Server, close(1005,'')),
    ws_reply_close(Server, 1005, ''),
    get_byte(A, 136), get_byte(A, 0).

ping(Mode, A, B) :-
    ws_open(B, Server, [role(server),framing(Mode)]),
    write_wire(A, [137,130,0,0,0,0,0,255,129,129,0,0,0,0,65]),
    ws_receive(Server, text('A')),
    get_byte(A, 138), get_byte(A, 2), get_byte(A, 0), get_byte(A, 255).

received(Mode, Bytes, Expected) :-
    pair(read_wire(Mode, client, 16, Bytes, [], Expected)).

rejected(Mode, Role, Max, Bytes, Options) :-
    catch(pair(read_wire(Mode, Role, Max, Bytes, Options, _)),
          error(websocket_protocol_error(_), _), Rejected = true),
    Rejected == true.

read_wire(Mode, Role, Max, Bytes, Options, Expected, A, B) :-
    write_wire(A, Bytes), close(A),
    ws_open(B, WS, [role(Role),framing(Mode),max_payload_length(Max)]),
    ws_receive(WS, Actual, Options),
    Actual = Expected.

write_wire(S, []) :- flush_output(S).
write_wire(S, [B|Bs]) :- put_byte(S, B), write_wire(S, Bs).
