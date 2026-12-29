% SPDX-License-Identifier: MIT
:- module(websocket_framing_tests, [run/0]).
:- use_module('./websocket.pl').
:- use_module(library(sockets)).

run :-
    vectors(prolog),
    rejected(prolog, client, 16, [129,126,0,1,65], []),
    ( predicate_property('$ws_open'(_,_,_,_), built_in)
    -> vectors(native), pair(activation(native))
    ; pair(activation(prolog)) ),
    writeln('WebSocket framing and message limits: ok').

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
    rejected(Mode, client, 16, [129,3,226,130,172], [max_payload_length(2)]),
    rejected(Mode, client, 16, [130,3,65,66,67], [max_payload_length(2)]).

% A real socket pair exercises both roles without using fixed ports.
pair(Goal) :-
    setup_call_cleanup(socket_server_open('127.0.0.1':Port, Listener, []),
        setup_call_cleanup(socket_client_open('127.0.0.1':Port, A, [type(binary)]),
            setup_call_cleanup(socket_server_accept(Listener, _, B, [type(binary)]),
                once(call(Goal, A, B)), close(B)),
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
