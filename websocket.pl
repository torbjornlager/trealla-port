% SPDX-License-Identifier: MIT

:- module(websocket,
    [ http_open_websocket/3,
      ws_open/3,
      ws_send/2,
      ws_receive/2,
      ws_receive/3,
      ws_close/3,
      ws_reply_close/3,
      ws_accept/3,
      ws_accept/4,
      websocket_server/2,
      websocket_server/3,
      websocket_server_start/3,
      websocket_server_start/4,
      websocket_server_stop/1,
      websocket_server_open/2,
      websocket_server_open/3,
      websocket_server_accept/3,
      websocket_server_accept/4,
      websocket_server_close/1
    ]).

/** <module> Native WebSocket transport for Trealla Prolog

This module implements the RFC 6455 opening handshake and wire framing using
ordinary Trealla socket streams.  It deliberately does not use Logtalk or a
foreign stream filter.  The public message terms follow the useful subset of
SWI-Prolog's WebSocket API: `text(Text)`, `binary(Bytes)`, `ping(Bytes)`,
`pong(Bytes)`, and `close(Code, Reason)`.

Both `ws://` and native Trealla `wss://` sockets are supported.  The latter
requires a Trealla build with OpenSSL enabled.  RFC 6455 subprotocol
negotiation is optional; Web Prolog servers prefer `web-prolog-sync-spawn-v1`
for correlated toplevel and spawn replies, and also offer `web-prolog-sync-v1`
for toplevel correlation alone. Unnegotiated legacy connections remain supported.
*/

:- use_module(runtime_text, [packed_string/1]).
:- use_module(native_thread_control, []).
:- use_module(library(sockets)).

:- meta_predicate(websocket_server(+, 2)).
:- meta_predicate(websocket_server(+, 2, +)).
:- meta_predicate(websocket_server_start(+, 2, -)).
:- meta_predicate(websocket_server_start(+, 2, -, +)).


                 /*******************************
                 *          PUBLIC API          *
                 *******************************/

%! http_open_websocket(+URL, -WebSocket, +Options) is det.
%
%  Open a client WebSocket. Recognised options are
%  `max_payload_length(Bytes)`, `header(Name, Value)`, `subprotocol(Atom)`,
%  `subprotocols(List)`, `optional_subprotocols(List)`,
%  `selected_subprotocol(-Protocol)` (or `none`), and `certfile(File)` for TLS
%  client credentials. Optional offers accept a legacy response with no selection;
%  strict subprotocol/subprotocols options retain their existing requirements.

http_open_websocket(URL, WebSocket, Options) :-
    ws_url(URL, Scheme, Host, Port, Path),
    websocket_client_socket_options(Scheme, Options, SocketOptions),
    socket_client_open(Host:Port, Stream, SocketOptions),
    catch(( client_handshake(Stream, Scheme, Host, Port, Path, Options),
            ws_open(Stream, WebSocket, [role(client)|Options]) ),
          Error, ( close(Stream), throw(Error) )).

%! ws_open(+Stream, -WebSocket, +Options) is det.
%
%  Wrap an already-upgraded bidirectional stream. `role(client)` means that
%  outgoing frames are masked; `role(server)` means incoming frames must be
%  masked. The default payload limit is 16 MiB.

%  framing(prolog) is the low-level default. Web Prolog uses framing(auto)
%  and requires the strict reader before switching to native framing.
%  framing(native) also permits stock Trealla's permissive frame reader.

ws_open(Stream, ws(Stream, Role, State), Options) :-
    option_value(role, Options, server, Role),
    ( memberchk(Role, [client,server]) -> true
    ; throw(error(domain_error(websocket_role, Role), ws_open/3))
    ),
    option_value(max_payload_length, Options, 16777216, Max),
    ( integer(Max), Max >= 0 -> true
    ; throw(error(domain_error(max_payload_length, Max), ws_open/3)) ),
    option_value(framing, Options, prolog, Mode),
    open_framing(Mode, Stream, Role, Max, State),
    ( integer(State) -> reset_input(Stream) ; true ).

% Keep the local upgrade, message terms and relay-owned close handshake.
% Trealla 4.2.12's higher-level ws_receive replies to close itself and
% substitutes 1000 for a missing status. Use its stream primitives here.
open_framing(prolog, _, _, Max, Max) :- !.
open_framing(auto, Stream, Role, Max, State) :- !,
    ( predicate_property('$wp_ws_read'(_,_,_,_,_), built_in), native_framing
    -> open_framing(native, Stream, Role, Max, State)
    ; State = Max ).
open_framing(native, Stream, Role, Max, native(Max)) :- !,
    ( native_framing -> '$ws_open'(Stream, Role, Max, null)
    ; throw(error(existence_error(websocket_framing, native), ws_open/3)) ).
open_framing(Mode, _, _, _, _) :-
    throw(error(domain_error(websocket_framing, Mode), ws_open/3)).

native_framing :-
    predicate_property('$ws_open'(_,_,_,_), built_in),
    predicate_property('$ws_write'(_,_,_,_), built_in),
    predicate_property('$ws_read'(_,_,_,_), built_in).

native_send(Stream, text(Text)) :- !,
    ( atom(Text) -> true
    ; packed_string(Text) -> true
    ; throw(error(type_error(text, Text), ws_send/2)) ),
    '$ws_write'(Stream, text, 0, Text).
native_send(Stream, close(Code, Reason)) :- !,
    close_payload(Code, Reason, _),
    '$ws_write'(Stream, close, Code, Reason).
native_send(Stream, binary(Bytes)) :- !,
    must_be_bytes(Bytes), string_codes(Data, Bytes),
    '$ws_write'(Stream, binary, 0, Data).
native_send(Stream, Message) :-
    ( Message = ping(Bytes) -> Op = ping
    ; Message = pong(Bytes) -> Op = pong
    ; throw(error(domain_error(websocket_message, Message), ws_send/2)) ),
    control_payload(Bytes), string_codes(Data, Bytes),
    '$ws_write'(Stream, Op, 0, Data).

% The node build checks lengths before reading a payload. A stock engine
% can still be selected explicitly, with tighter limits checked on delivery.
:- if(predicate_property('$wp_ws_read'(_,_,_,_,_), built_in)).
native_read(S, Op, Code, Data, Limit) :- '$wp_ws_read'(S, Op, Code, Data, Limit).
:- else.
native_read(S, Op, Code, Data, _) :- '$ws_read'(S, Op, Code, Data).
:- endif.

% Read into fresh variables even when the caller supplied a pattern.
% The engine bounds the aggregate data size before allocating a buffer.
native_receive(Stream, Max, Limit, Message) :-
    catch(native_read(Stream, Op, Code, Data, Limit),
          error(resource_error(max_message_size), _),
          protocol_error(message_limit(Limit))),
    ( Op == eof -> Message = end_of_file
    ; Op == error -> ( Data == utf8 -> protocol_error(invalid_utf8)
                     ; protocol_error(Data) )
    ; Op == text ->
        ( Limit < Max -> native_text_limit(Data, 0, Limit) ; true ),
        atom_chars(Text, Data), Message = text(Text)
    ; Op == binary ->
        string_codes(Data, Bytes),
        ( Limit < Max -> length(Bytes, N), check_limit(N, Limit) ; true ),
        Message = binary(Bytes)
    ; Op == close ->
        ( Code == 1005 -> true ; native_text_limit(Data, 2, Limit) ),
        atom_chars(Reason, Data), Message = close(Code, Reason)
    ; length(Data, Size), check_limit(Size, Limit),
      ( Op == ping -> '$ws_write'(Stream, pong, 0, Data) ; true ),
      native_receive(Stream, Max, Limit, Message)
    ).

% Native text and close reasons are already packed UTF-8. Count their
% wire bytes directly. A close status contributes two more bytes.
:- if(predicate_property('$byte_length'(_,_), built_in)).
native_text_limit(Data, Offset, Limit) :-
    '$byte_length'(Data, N), Size is N + Offset, check_limit(Size, Limit).
:- else.
native_text_limit(Data, Offset, Limit) :-
    string_codes(Data, Codes), utf8_encode(Codes, Bytes),
    length(Bytes, N), Size is N + Offset, check_limit(Size, Limit).
:- endif.

check_limit(Size, Limit) :-
    ( Size =< Limit -> true ; protocol_error(payload_too_large(Size, Limit)) ).

% 1005 represents an absent status and must never appear on the wire.
ws_reply_close(ws(Stream, _, native(_)), 1005, '') :- !,
    '$ws_write'(Stream, close, 0, []).
ws_reply_close(WS, 1005, '') :- !, send_frame(WS, 8, []).
ws_reply_close(WS, Code, Reason) :- ws_send(WS, close(Code, Reason)).

%! ws_send(+WebSocket, +Message) is det.

ws_send(ws(Stream, _, native(_)), Message) :- !,
    native_send(Stream, Message).
ws_send(WS, text(Text)) :- !,
    text_codes(Text, Codes), utf8_encode(Codes, Payload),
    send_frame(WS, 1, Payload).
ws_send(WS, binary(Payload)) :- !,
    must_be_bytes(Payload), send_frame(WS, 2, Payload).
ws_send(WS, ping(Payload)) :- !,
    control_payload(Payload), send_frame(WS, 9, Payload).
ws_send(WS, pong(Payload)) :- !,
    control_payload(Payload), send_frame(WS, 10, Payload).
ws_send(WS, close(Code, Reason)) :- !,
    close_payload(Code, Reason, Payload), send_frame(WS, 8, Payload).
ws_send(_, Message) :-
    throw(error(domain_error(websocket_message, Message), ws_send/2)).

%! ws_receive(+WebSocket, -Message) is det.
%! ws_receive(+WebSocket, -Message, +Options) is det.
%
%  Read one complete message. Fragmented data messages are reassembled.
%  Ping frames are answered automatically and pong frames are skipped.

% With no per-read override the connection limit already is the effective
% limit. Avoid constructing an option term for every native message.
ws_receive(ws(Stream, _, native(Max)), Message) :- !,
    native_receive(Stream, Max, Max, Message).
ws_receive(WS, Message) :-
    ws_receive(WS, Message, []).

ws_receive(ws(Stream, _, native(Max)), Message, Options) :- !,
    option_value(max_payload_length, Options, Max, Requested),
    Limit is min(Max, Requested),
    native_receive(Stream, Max, Limit, Message).
ws_receive(ws(Stream, Role, DefaultMax), Message, Options) :-
    option_value(max_payload_length, Options, DefaultMax, Max),
    Limit is min(DefaultMax, Max),
    prolog_receive(ws(Stream, Role, Limit), Message).

%! ws_close(+WebSocket, +Code, +Reason) is det.

ws_close(ws(Stream, Role, Max), Code, Reason) :-
    catch(ws_send(ws(Stream, Role, Max), close(Code, Reason)), _, true),
    ( integer(Max) -> forget_input(Stream) ; true ),
    close(Stream).

%! websocket_server_open(+Port, -Server) is det.
%! websocket_server_accept(+Server, -WebSocket, -Path) is det.
%! websocket_server_accept(+Server, -WebSocket, -Path, +Options) is det.
%! websocket_server_close(+Server) is det.
%
%  Low-level standalone server API. Each accepted socket has completed its
%  HTTP upgrade when this predicate returns. The caller owns the WebSocket.

websocket_server_open(Port, websocket_server(Socket)) :-
    websocket_server_open(Port, websocket_server(Socket), []).

websocket_server_open(Port, websocket_server(Socket), Options) :-
    websocket_server_socket_options(Options, SocketOptions),
    socket_server_open(Port, Socket, SocketOptions).

websocket_server_accept(Server, WebSocket, Path) :-
    websocket_server_accept(Server, WebSocket, Path, []).

websocket_server_accept(websocket_server(Socket), WebSocket, Path, Options) :-
    socket_server_accept(Socket, _, Stream, [type(binary)]),
    catch(( server_handshake(Stream, Path, Options),
            ws_open(Stream, WebSocket, [role(server)|Options]) ),
          Error, ( close(Stream), throw(Error) )).

websocket_server_close(websocket_server(Socket)) :-
    socket_server_close(Socket).

%! websocket_server(+Port, :Handler) is det.
%
%  Run a concurrent server in the calling thread. Every accepted connection
%  is upgraded and handled in its own detached thread by calling
%  `Handler(WebSocket, Path)`. This predicate normally does not return.

websocket_server(Port, Handler) :-
    websocket_server(Port, Handler, []).

websocket_server(Port, Handler, Options) :-
    websocket_server_open(Port, websocket_server(Socket), Options),
    catch(websocket_accept_loop(Socket, Handler, Options), Error,
          ( socket_server_close(Socket), throw(Error) )).

%! websocket_server_start(+Port, :Handler, -Server) is det.
%! websocket_server_stop(+Server) is det.
%
%  Start the concurrent server in a joinable listener thread and return
%  immediately. `websocket_server_stop/1` closes the listener and waits for
%  it to terminate. Existing connection handlers are detached and finish
%  independently.

websocket_server_start(Port, Handler, websocket_running(Socket, Thread)) :-
    websocket_server_start(Port, Handler, websocket_running(Socket, Thread), []).

websocket_server_start(Port, Handler, websocket_running(Socket, Thread), Options) :-
    websocket_server_open(Port, websocket_server(Socket), Options),
    catch(thread_create(websocket_accept_loop(Socket, Handler, Options), Thread,
                        [detached(false)]),
          Error,
          ( socket_server_close(Socket), throw(Error) )).

websocket_server_stop(websocket_running(Socket, Thread)) :-
    catch(socket_server_close(Socket), _, true),
    catch(native_thread_control:cancel(Thread), _, true),
    catch(thread_join(Thread, _), _, true).

websocket_accept_loop(Socket, Handler, Options) :-
    ( catch(socket_server_accept(Socket, _, Stream, [type(binary)]), Error,
            ( format(user_error, 'websocket: accept error: ~q~n', [Error]), fail ))
    -> ( catch(thread_create(websocket_serve_connection(Stream, Handler, Options), _,
                             [detached(true)]),
               ThreadError,
               ( close(Stream), throw(ThreadError) ))
       -> true
       ;  close(Stream)
       )
    ;  true
    ),
    websocket_accept_loop(Socket, Handler, Options).

websocket_serve_connection(Stream, Handler, Options) :-
    catch(
        ( read_http_line(Stream, Request),
          request_line(Request, Path),
          read_headers(Stream, Headers),
          server_handshake_response(Stream, Headers, Options),
          ws_open(Stream, WebSocket, [role(server)|Options]),
          setup_call_cleanup(true, call(Handler, WebSocket, Path), forget_input(Stream))
        ),
        Error,
        format(user_error, 'websocket: connection error: ~q~n', [Error])
    ),
    catch(close(Stream), _, true).


                 /*******************************
                 *       OPENING HANDSHAKE      *
                 *******************************/

client_handshake(Stream, Scheme, Host, Port, Path, Options) :-
    random_bytes(16, Nonce), base64_encode(Nonce, Key),
    write_http(Stream, 'GET ~w HTTP/1.1\r\n', [Path]),
    request_host(Scheme, Host, Port, Authority),
    write_http(Stream, 'Host: ~w\r\n', [Authority]),
    write_http(Stream, 'Upgrade: websocket\r\nConnection: Upgrade\r\n', []),
    write_http(Stream, 'Sec-WebSocket-Key: ~w\r\nSec-WebSocket-Version: 13\r\n', [Key]),
    write_client_subprotocol(Stream, Options),
    write_extra_headers(Stream, Options),
    write_http(Stream, '\r\n', []), flush_output(Stream),
    read_http_line(Stream, Status),
    ( status_101(Status) -> true
    ; throw(error(websocket_handshake(status(Status)), http_open_websocket/3))
    ),
    read_headers(Stream, Headers),
    require_token_header(Headers, upgrade, websocket),
    require_token_header(Headers, connection, upgrade),
    header_value(Headers, 'sec-websocket-accept', GotAccept),
    websocket_accept(Key, ExpectedAccept),
    ( GotAccept == ExpectedAccept -> true
    ; throw(error(websocket_handshake(bad_accept(GotAccept)),
                  http_open_websocket/3))
    ),
    validate_client_subprotocol(Headers, Options).

% Use the canonical authority for default ports. Strict reverse proxies and
% node admission compare this authority with the advertised node identity.
request_host(Scheme, Host, Port, Authority) :-
    ( websocket_default_port(Scheme, Port) -> Authority=Host
    ; format(atom(Authority), '~w:~w', [Host,Port]) ).

server_handshake(Stream, Path, Options) :-
    read_http_line(Stream, Request),
    request_line(Request, Path),
    read_headers(Stream, Headers),
    server_handshake_response(Stream, Headers, Options).

%! ws_accept(+Stream, +Headers, -WebSocket) is det.
%
%  Complete a server-side upgrade after an HTTP server has already parsed
%  the request. `Headers` is a list of lowercase `Name-Value` atom pairs.
%  This is the socket-handoff point used by a shared HTTP/WebSocket listener.

ws_accept(Stream, Headers, WebSocket) :-
    ws_accept(Stream, Headers, WebSocket, []).

ws_accept(Stream, Headers, WebSocket, Options) :-
    server_handshake_response(Stream, Headers, Options),
    ws_open(Stream, WebSocket, [role(server)|Options]).

server_handshake_response(Stream, Headers) :-
    server_handshake_response(Stream, Headers, []).

server_handshake_response(Stream, Headers, Options) :-
    require_token_header(Headers, upgrade, websocket),
    require_token_header(Headers, connection, upgrade),
    header_value(Headers, 'sec-websocket-version', Version),
    ( Version == '13' -> true
    ; throw(error(websocket_handshake(version(Version)),
                  websocket_server_accept/3))
    ),
    header_value(Headers, 'sec-websocket-key', Key),
    ( valid_websocket_key(Key) -> true
    ; throw(error(websocket_handshake(invalid_key(Key)),
                  websocket_server_accept/3))
    ),
    websocket_accept(Key, Accept),
    write_http(Stream, 'HTTP/1.1 101 Switching Protocols\r\n', []),
    write_http(Stream, 'Upgrade: websocket\r\nConnection: Upgrade\r\n', []),
    write_http(Stream, 'Sec-WebSocket-Accept: ~w\r\n', [Accept]),
    server_subprotocol(Stream, Headers, Options),
    write_http(Stream, '\r\n', []),
    flush_output(Stream).

write_extra_headers(_, []).
write_extra_headers(Stream, [header(Name, Value)|Options]) :- !,
    write_http(Stream, '~w: ~w\r\n', [Name, Value]),
    write_extra_headers(Stream, Options).
write_extra_headers(Stream, [_|Options]) :-
    write_extra_headers(Stream, Options).

write_client_subprotocol(Stream, Options) :-
    ( memberchk(subprotocol(Protocol), Options) ->
        write_http(Stream, 'Sec-WebSocket-Protocol: ~w\r\n', [Protocol])
    ; memberchk(subprotocols(Protocols), Options), Protocols \== [] ->
        join_protocols(Protocols, Header),
        write_http(Stream, 'Sec-WebSocket-Protocol: ~w\r\n', [Header])
    ; memberchk(optional_subprotocols(Protocols), Options), Protocols \== [] ->
        join_protocols(Protocols, Header),
        write_http(Stream, 'Sec-WebSocket-Protocol: ~w\r\n', [Header])
    ; true
    ).

validate_client_subprotocol(Headers, Options) :-
    ( memberchk(subprotocol(Expected), Options) ->
        header_value(Headers, 'sec-websocket-protocol', Selected),
        ( Selected == Expected -> true
        ; throw(error(websocket_handshake(subprotocol(Selected)),
                      http_open_websocket/3)) )
    ; memberchk(subprotocols(Offered), Options) ->
        header_value(Headers, 'sec-websocket-protocol', Selected),
        ( memberchk(Selected, Offered) -> true
        ; throw(error(websocket_handshake(subprotocol(Selected)),
                      http_open_websocket/3)) )
    ; memberchk(optional_subprotocols(Offered), Options) ->
        ( memberchk('sec-websocket-protocol'-Selected, Headers)
        -> ( memberchk(Selected, Offered) -> true
           ; throw(error(websocket_handshake(subprotocol(Selected)),http_open_websocket/3)) )
        ; Selected = none )
    ; Selected = none
    ),
    ( memberchk(selected_subprotocol(Result), Options) -> Result = Selected ; true ).

server_subprotocol(Stream, Headers, Options) :-
    \+ memberchk(subprotocol(_), Options),
    \+ memberchk(subprotocols(_), Options),
    memberchk(optional_subprotocols(Protocols), Options), !,
    ( memberchk('sec-websocket-protocol'-OfferedHeader, Headers),
      protocol_atoms(OfferedHeader, Offered),
      select_optional_protocol(Protocols, Offered, Selected)
    -> write_http(Stream, 'Sec-WebSocket-Protocol: ~w\r\n', [Selected])
    ; true ).
server_subprotocol(Stream, Headers, Options) :-
    ( memberchk(subprotocol(Required), Options) -> Acceptable = [Required]
    ; memberchk(subprotocols(Acceptable), Options) -> true
    ; Acceptable = []
    ),
    ( Acceptable == [] -> true
    ; header_value(Headers, 'sec-websocket-protocol', OfferedHeader),
      protocol_atoms(OfferedHeader, Offered),
      select_protocol(Acceptable, Offered, Selected),
      write_http(Stream, 'Sec-WebSocket-Protocol: ~w\r\n', [Selected])
    ).

select_optional_protocol([Protocol|_], Offered, Protocol) :-
    memberchk(Protocol, Offered), !.
select_optional_protocol([_|Protocols], Offered, Selected) :-
    select_optional_protocol(Protocols, Offered, Selected).

select_protocol([Protocol|_], Offered, Protocol) :-
    memberchk(Protocol, Offered), !.
select_protocol([_|Protocols], Offered, Selected) :-
    select_protocol(Protocols, Offered, Selected).
select_protocol([], _, _) :-
    throw(error(websocket_handshake(no_acceptable_subprotocol), ws_accept/4)).

protocol_atoms(Header, Protocols) :-
    atomic_list_concat(Raw, ',', Header), trim_atoms(Raw, Protocols).

join_protocols([Protocol], Protocol) :- !.
join_protocols([Protocol|Protocols], Header) :-
    join_protocols(Protocols, Rest),
    atomic_list_concat([Protocol, Rest], ', ', Header).

% Trealla intentionally rejects format/3 on binary streams. HTTP handshake
% bytes are ASCII, so format into an atom and emit its codes explicitly.
write_http(Stream, Format, Arguments) :-
    format(atom(Atom), Format, Arguments),
    atom_codes(Atom, Bytes),
    write_bytes(Stream, Bytes).

status_101(Codes) :-
    atom_codes('HTTP/1.1 101', Prefix), append(Prefix, _, Codes), !.
status_101(Codes) :-
    atom_codes('HTTP/1.0 101', Prefix), append(Prefix, _, Codes).

request_line(Codes, Path) :-
    atom_codes(Line, Codes),
    atomic_list_concat(['GET', Path0, Version], ' ', Line),
    ( Version == 'HTTP/1.1' ; Version == 'HTTP/1.0' ), !,
    Path = Path0.
request_line(Line, _) :-
    throw(error(websocket_handshake(request_line(Line)),
                websocket_server_accept/3)).

read_headers(Stream, Headers) :-
    read_http_line(Stream, Line),
    ( Line == [] -> Headers = []
    ; parse_header(Line, Header),
      Headers = [Header|Rest],
      read_headers(Stream, Rest)
    ).

parse_header(Codes, Name-Value) :-
    append(NameCodes, [0':|RawValue], Codes), !,
    trim_space(RawValue, ValueCodes),
    ascii_lower_codes(NameCodes, LowerNameCodes), atom_codes(Name, LowerNameCodes),
    atom_codes(Value, ValueCodes).
parse_header(Line, _) :-
    throw(error(websocket_handshake(header(Line)), websocket_server_accept/3)).

header_value([Name-Value|_], Name, Value) :- !.
header_value([_|Headers], Name, Value) :-
    header_value(Headers, Name, Value).
header_value([], Name, _) :-
    throw(error(websocket_handshake(missing_header(Name)), websocket/0)).

require_token_header(Headers, Name, Token) :-
    header_value(Headers, Name, Value),
    atom_codes(Value, ValueCodes), ascii_lower_codes(ValueCodes, LowerCodes),
    atom_codes(Lower, LowerCodes),
    atomic_list_concat(Parts0, ',', Lower),
    trim_atoms(Parts0, Parts),
    ( memberchk(Token, Parts) -> true
    ; throw(error(websocket_handshake(header_value(Name, Value)), websocket/0))
    ).

trim_atoms([], []).
trim_atoms([A|As], [T|Ts]) :-
    atom_codes(A, Cs), trim_space(Cs, Ds), atom_codes(T, Ds),
    trim_atoms(As, Ts).

read_http_line(Stream, Line) :-
    get_byte(Stream, B),
    ( B =:= -1 -> throw(error(websocket_handshake(unexpected_eof), websocket/0))
    ; B =:= 13 ->
        get_byte(Stream, LF),
        ( LF =:= 10 -> Line = []
        ; throw(error(websocket_handshake(bad_line_ending), websocket/0)) )
    ; Line = [B|Rest], read_http_line(Stream, Rest)
    ).

trim_space(Codes, Trimmed) :-
    drop_space(Codes, Left), reverse(Left, Rev),
    drop_space(Rev, RevTrimmed), reverse(RevTrimmed, Trimmed).

drop_space([C|Cs], Rest) :- (C =:= 32 ; C =:= 9), !, drop_space(Cs, Rest).
drop_space(Cs, Cs).

ascii_lower_codes([], []).
ascii_lower_codes([C|Cs], [L|Ls]) :-
    ( C >= 65, C =< 90 -> L is C + 32 ; L = C ),
    ascii_lower_codes(Cs, Ls).

% A canonical base64 encoding of exactly 16 bytes is 24 characters: 22
% alphabet characters followed by `==`.
valid_websocket_key(Key) :-
    atom_codes(Key, Codes),
    length(Codes, 24),
    append(Body, [0'=,0'=], Codes),
    length(Body, 22),
    base64_body(Body).

base64_body([]).
base64_body([C|Cs]) :-
    ( C >= 0'A, C =< 0'Z
    ; C >= 0'a, C =< 0'z
    ; C >= 0'0, C =< 0'9
    ; C =:= 0'+
    ; C =:= 0'/
    ),
    base64_body(Cs).


                 /*******************************
                 *            FRAMES            *
                 *******************************/

send_frame(ws(Stream, Role, _), Opcode, Payload) :-
    length(Payload, Length),
    ( Opcode >= 8, Length > 125 ->
        throw(error(domain_error(websocket_control_payload, Length), ws_send/2))
    ; true
    ),
    First is 128 \/ Opcode,
    put_byte(Stream, First),
    ( Role == client ->
        random_bytes(4, Key), Mask = 128
    ; Key = [], Mask = 0
    ),
    write_length(Stream, Mask, Length),
    write_bytes(Stream, Key),
    ( Key == [] -> Wire = Payload ; mask_bytes(Payload, Key, 0, Wire) ),
    write_bytes(Stream, Wire), flush_output(Stream).

write_length(Stream, Mask, Length) :-
    ( Length =< 125 -> Byte is Mask \/ Length, put_byte(Stream, Byte)
    ; Length =< 65535 ->
        Byte is Mask \/ 126, put_byte(Stream, Byte), put_uint(Stream, 2, Length)
    ; Length < 9223372036854775808 ->
        Byte is Mask \/ 127, put_byte(Stream, Byte), put_uint(Stream, 8, Length)
    ; throw(error(domain_error(websocket_payload_length, Length), ws_send/2))
    ).

% Stock 4.2.12 supports binary memory streams and length-aware block I/O.
% Keep the legacy byte reader for older engines.
:- if(predicate_property('$byte_length'(_,_), built_in)).

:- dynamic(ws_reader/1).
:- dynamic(ws_bytes/2).
:- dynamic(ws_fragment/3).
:- dynamic(ws_piece/2).
:- catch(mutex_create(_, [alias('$ws_readers')]),
         error(permission_error(create, mutex, '$ws_readers'), _), true).

% Serialize only the reservation. A second reader (including another task
% on the same thread) must fail immediately while the first waits for I/O.
reserve_reader(S) :-
    with_mutex('$ws_readers',
        ( ws_reader(S) -> throw(error(permission_error(input,busy_stream,S), ws_receive/2))
        ; assertz(ws_reader(S)) )).

% A closed stream number can be reused. Clear its old input on open,
% but never disturb an active reader.
reset_input(S) :-
    setup_call_cleanup(reserve_reader(S), forget_input(S), retractall(ws_reader(S))).

forget_input(S) :-
    retractall(ws_bytes(S,_)),
    retractall(ws_fragment(S,_,_)),
    retractall(ws_piece(S,_)).

% A file reader may interleave ws_receive with raw peeks. Keep the exact
% byte reader there. Trealla sockets are non-repositionable update streams.
prolog_receive(ws(S,Role,Max), Message) :-
    ( stream_property(S, mode(update)), \+ stream_property(S, reposition(true))
    -> setup_call_cleanup(reserve_reader(S),
           once(buffered_receive(ws(S,Role,Max), Message)),
           retractall(ws_reader(S)))
    ; receive_message(ws(S,Role,Max), none, [], Message) ).

% Wait outside sig_atomic. On a nonblocking socket '$bread' with count zero
% takes a single available block (up to 1024 bytes), including the peek.
% Keep it until the frame commits, even if the reading task is cancelled.
% read_string on a binary memory stream maps each octet to one character.
next_block(S, Block) :-
    peek_byte(S, First), First >= 0,
    sig_atomic((
        '$bread'(S, 0, Raw), '$byte_length'(Raw, N),
        setup_call_cleanup(open_string(Raw, T),
            (set_stream(T, type(binary)), read_string(T, N, Block)), close(T)),
        assertz(ws_bytes(S,Block))
    )).

% On takeover replay just the unfinished frame. A smaller per-read limit
% also applies to the data fragments that have already committed.
buffered_receive(WS, Message) :-
    WS = ws(S,Role,Max),
    ( ws_fragment(S,Kind,Total) -> Fragment=fragment(Kind)
    ; Fragment=none, Total=0 ),
    ( Total > Max -> protocol_error(message_limit(Max)) ; true ),
    findall(B, ws_bytes(S,B), Saved),
    ( frame_input(S, Saved, Input)
    -> wire_part(S, 2, Input, [B0,B1], After),
       frame_header(B0,B1,Role,Fin,Opcode,Masked,Tag),
       wire_length(S, Tag, After, N, Body),
       ( N > Max -> protocol_error(payload_too_large) ; true ),
       Size is Total+N,
       validate_frame(Opcode, Fin, N, Fragment, Size, Max),
       Count is N + 4*Masked,
       wire_part(S, Count, Body, Bytes, Rest),
       ( Masked == 1 -> Bytes=[A,B2,C,D|Wire], unmask(Wire,A,B2,C,D,Payload)
       ; Payload=Bytes ),
       deliver_frame(WS,Fin,Opcode,Payload,Rest,Size,Fragment,Message)
    ; sig_atomic(forget_input(S)), Message=end_of_file ).

frame_input(S, [], [First]) :- next_block(S,First).
frame_input(_, [B|Bs], [B|Bs]).

validate_frame(Op, Fin, N, _, _, _) :- Op >= 8, !,
    ( Fin==1, N=<125 -> true ; protocol_error(control_frame) ).
validate_frame(Op, _, _, Fragment, Size, Max) :-
    ( Op==0, Fragment==none -> protocol_error(continuation)
    ; Op\==0, Fragment\==none -> protocol_error(fragment(Op,Fragment))
    ; true ),
    ( Size > Max -> protocol_error(message_limit(Max)) ; true ).

wire_length(_, Tag, Blocks, Tag, Blocks) :- Tag<126, !.
wire_length(S, Tag, Blocks, N, Body) :-
    ( Tag==126 -> Count=2 ; Count=8 ),
    wire_part(S, Count, Blocks, Bytes, Body),
    uint_bytes(Bytes, 0, N),
    check_length(Tag, N).

uint_bytes([], N, N).
uint_bytes([B|Bs], V, N) :- V1 is (V << 8) \/ B, uint_bytes(Bs,V1,N).

% Split only the last block. Never concatenate a growing payload prefix.
wire_part(_, 0, Blocks, [], Blocks) :- !.
wire_part(S, N, [], Bytes, Rest) :- !,
    ( next_block(S,B) -> wire_part(S,N,[B],Bytes,Rest)
    ; protocol_error(unexpected_eof) ).
wire_part(S, N, [B|Bs], Bytes, Rest) :-
    string_length(B,L),
    ( L==N -> string_codes(B,Bytes), Rest=Bs
    ; L>N ->
        Left is L-N,
        sub_string(B,0,N,Left,Head), sub_string(B,N,Left,0,Tail),
        string_codes(Head,Bytes), Rest=[Tail|Bs]
    ; Need is N-L, string_codes(B,Prefix),
      wire_part(S,Need,Bs,More,Rest), append(Prefix,More,Bytes) ).

unmask([],_,_,_,_,[]).
unmask([B|Bs],K,A,C,D,[M|Ms]) :-
    M is xor(B,K), unmask(Bs,A,C,D,K,Ms).

% Only the final block can extend into the next frame.
commit_input(S, Rest) :-
    retractall(ws_bytes(S,_)),
    ( Rest=[B] -> assertz(ws_bytes(S,B)) ; Rest=[] ).

deliver_frame(WS,Fin,Op,Payload,Rest,Size,Frag,Message) :-
    WS=ws(S,_,_),
    ( Op >= 9 ->
        sig_atomic((commit_input(S,Rest), (Op==9 -> ws_send(WS,pong(Payload)) ; true))),
        buffered_receive(WS,Message)
    ; Fin==0 ->
        ( Frag==none -> Kind=Op ; Frag=fragment(Kind) ),
        string_codes(Piece,Payload),
        sig_atomic((commit_input(S,Rest), retractall(ws_fragment(S,_,_)),
                    assertz(ws_fragment(S,Kind,Size)),
                    ( Payload=[] -> true ; assertz(ws_piece(S,Piece)) ))),
        buffered_receive(WS,Message)
    ; ( Op==8 -> parse_close_payload(Payload,Result)
      ; Frag==none -> complete_message(Op,Payload,Result)
      ; Frag=fragment(Kind),
        findall(Part,(ws_piece(S,P),string_codes(P,Part)),Parts),
        append(Parts,[Payload],Ordered), append(Ordered,All),
        complete_message(Kind,All,Result) ),
      sig_atomic((commit_input(S,Rest), retractall(ws_fragment(S,_,_)), retractall(ws_piece(S,_)))),
      Message=Result ).

:- else.

reset_input(_).
forget_input(_).
prolog_receive(WS, Message) :- receive_message(WS, none, [], Message).

:- endif.

read_frame(ws(Stream, Role, Max), Fin, Opcode, Payload) :-
    get_byte(Stream, B0),
    ( B0 =:= -1 -> Fin = eof, Opcode = eof, Payload = []
    ; get_required_byte(Stream, B1),
      frame_header(B0,B1,Role,Fin,Opcode,Masked,Len0),
      read_length(Stream, Len0, Length),
      ( Length =< Max -> true ; protocol_error(payload_too_large(Length, Max)) ),
      ( Opcode >= 8, (Fin =\= 1 ; Length > 125) -> protocol_error(control_frame)
      ; true ),
      ( Masked =:= 1 -> read_n(Stream, 4, Key) ; Key = [] ),
      read_n(Stream, Length, Wire),
      ( Key == [] -> Payload = Wire ; mask_bytes(Wire, Key, 0, Payload) )
    ).

read_length(Stream, 126, N) :- !, read_uint(Stream, 2, N), check_length(126,N).
read_length(Stream, 127, N) :- !, read_uint(Stream, 8, N), check_length(127,N).
read_length(_, N, N).

receive_message(WS, Fragment, Acc, Message) :-
    read_frame(WS, Fin, Opcode, Payload),
    receive_frame(Fin, Opcode, Payload, WS, Fragment, Acc, Message).

receive_frame(eof, eof, _, _, _, _, end_of_file) :- !.
receive_frame(_, 9, Payload, WS, Fragment, Acc, Message) :- !,
    ws_send(WS, pong(Payload)),
    receive_message(WS, Fragment, Acc, Message).
receive_frame(_, 10, _, WS, Fragment, Acc, Message) :- !,
    receive_message(WS, Fragment, Acc, Message).
receive_frame(_, 8, Payload, _, _, _, Message) :- !,
    parse_close_payload(Payload, Message).
receive_frame(1, 1, Payload, _, none, _, text(Text)) :- !,
    utf8_decode(Payload, Codes), atom_codes(Text, Codes).
receive_frame(1, 2, Payload, _, none, _, binary(Payload)) :- !.
receive_frame(0, Opcode, Payload, WS, none, _, Message) :-
    memberchk(Opcode, [1,2]), !,
    receive_message(WS, fragment(Opcode), Payload, Message).
receive_frame(Fin, 0, Payload, WS, fragment(Opcode), Acc0, Message) :- !,
    append(Acc0, Payload, Acc),
    WS = ws(_, _, Max), length(Acc, Total),
    ( Total =< Max -> true ; protocol_error(message_too_large(Total, Max)) ),
    ( Fin =:= 1 -> complete_message(Opcode, Acc, Message)
    ; receive_message(WS, fragment(Opcode), Acc, Message)
    ).
receive_frame(_, Opcode, _, _, Fragment, _, _) :-
    protocol_error(fragment(Opcode, Fragment)).

frame_header(B0, B1, Role, Fin, Opcode, Masked, Len0) :-
    ( B0 /\ 112 =:= 0 -> true
    ; protocol_error(reserved_bits) ),
    Fin is (B0 >> 7) /\ 1,
    Opcode is B0 /\ 15,
    valid_opcode(Opcode),
    Masked is (B1 >> 7) /\ 1,
    validate_mask(Role, Masked),
    Len0 is B1 /\ 127.

valid_opcode(O) :- memberchk(O, [0,1,2,8,9,10]), !.
valid_opcode(O) :- protocol_error(opcode(O)).

validate_mask(server, 1) :- !.
validate_mask(client, 0) :- !.
validate_mask(Role, Masked) :- protocol_error(mask(Role, Masked)).

check_length(126, Length) :- !,
    ( Length >= 126 -> true ; protocol_error(non_minimal_length) ).
check_length(127, Length) :-
    ( Length >= 65536, Length < 9223372036854775808 -> true
    ; protocol_error(invalid_64_bit_length) ).

complete_message(1, Payload, text(Text)) :-
    utf8_decode(Payload, Codes), atom_codes(Text, Codes).
complete_message(2, Payload, binary(Payload)).

parse_close_payload([], close(1005, '')) :- !.
parse_close_payload([_], _) :- !, protocol_error(close_payload).
parse_close_payload([A,B|ReasonBytes], close(Code, Reason)) :-
    Code is (A << 8) \/ B,
    valid_close_code(Code),
    utf8_decode(ReasonBytes, ReasonCodes), atom_codes(Reason, ReasonCodes).

close_payload(Code, Reason, [A,B|Bytes]) :-
    valid_close_code(Code),
    text_codes(Reason, Codes), utf8_encode(Codes, Bytes),
    length(Bytes, N), N =< 123,
    A is (Code >> 8) /\ 255, B is Code /\ 255.

valid_close_code(Code) :-
    integer(Code), Code >= 1000, Code < 5000,
    \+ memberchk(Code, [1004,1005,1006,1015]),
    ( Code < 1016 ; Code >= 3000 ), !.
valid_close_code(Code) :- protocol_error(close_code(Code)).

control_payload(Payload) :-
    must_be_bytes(Payload), length(Payload, N),
    ( N =< 125 -> true
    ; throw(error(domain_error(websocket_control_payload, N), ws_send/2))
    ).

protocol_error(Reason) :-
    throw(error(websocket_protocol_error(Reason), websocket/0)).


                 /*******************************
                 *        BYTE UTILITIES        *
                 *******************************/

get_required_byte(Stream, Byte) :-
    get_byte(Stream, Byte),
    ( Byte =:= -1 -> protocol_error(unexpected_eof) ; true ).

read_n(_, 0, []) :- !.
read_n(Stream, N, [B|Bs]) :-
    N > 0, get_required_byte(Stream, B), N1 is N - 1,
    read_n(Stream, N1, Bs).

write_bytes(_, []).
write_bytes(Stream, [B|Bs]) :- put_byte(Stream, B), write_bytes(Stream, Bs).

read_uint(Stream, N, Value) :- read_uint(Stream, N, 0, Value).
read_uint(_, 0, Value, Value) :- !.
read_uint(Stream, N, Acc, Value) :-
    get_required_byte(Stream, B), Acc1 is (Acc << 8) \/ B,
    N1 is N - 1, read_uint(Stream, N1, Acc1, Value).

put_uint(_, 0, _) :- !.
put_uint(Stream, N, Value) :-
    Shift is (N - 1) * 8, B is (Value >> Shift) /\ 255,
    put_byte(Stream, B), N1 is N - 1, put_uint(Stream, N1, Value).

mask_bytes([], _, _, []).
mask_bytes([B|Bs], Key, I, [M|Ms]) :-
    J is I mod 4, nth0(J, Key, K), M is xor(B, K),
    I1 is I + 1, mask_bytes(Bs, Key, I1, Ms).

must_be_bytes([]).
must_be_bytes([B|Bs]) :- integer(B), B >= 0, B =< 255, must_be_bytes(Bs).

text_codes(Text, Codes) :- atom(Text), !, atom_codes(Text, Codes).
text_codes(Text, Codes) :- packed_string(Text), !, string_codes(Text, Codes).
text_codes(Text, _) :- throw(error(type_error(text, Text), ws_send/2)).

option_value(Name, Options, Default, Value) :-
    Option =.. [Name, Found],
    ( memberchk(Option, Options) -> Value = Found ; Value = Default ).


                 /*******************************
                 *             UTF-8            *
                 *******************************/

utf8_encode([], []).
utf8_encode([C|Cs], Bytes) :-
    utf8_code(C, Head), append(Head, Rest, Bytes), utf8_encode(Cs, Rest).

utf8_code(C, [C]) :- C >= 0, C =< 127, !.
utf8_code(C, [B1,B2]) :- C >= 128, C =< 2047, !,
    B1 is 192 \/ (C >> 6), B2 is 128 \/ (C /\ 63).
utf8_code(C, [B1,B2,B3]) :- C >= 2048, C =< 65535,
    (C < 55296 ; C > 57343), !,
    B1 is 224 \/ (C >> 12), B2 is 128 \/ ((C >> 6) /\ 63),
    B3 is 128 \/ (C /\ 63).
utf8_code(C, [B1,B2,B3,B4]) :- C >= 65536, C =< 1114111, !,
    B1 is 240 \/ (C >> 18), B2 is 128 \/ ((C >> 12) /\ 63),
    B3 is 128 \/ ((C >> 6) /\ 63), B4 is 128 \/ (C /\ 63).
utf8_code(C, _) :- protocol_error(invalid_unicode(C)).

% Avoid constructing an output tail for the overwhelmingly common ASCII case.
% Trealla 3.13.2 can otherwise leave that tail unable to unify with [] when this
% predicate runs in the WebSocket reader actor.
utf8_decode(Bytes, Codes) :-
    ascii_bytes(Bytes), !,
    Codes = Bytes.
utf8_decode(Bytes, Codes) :-
    utf8_decode_non_ascii(Bytes, Codes).

ascii_bytes([]).
ascii_bytes([B|Bs]) :- B =< 127, ascii_bytes(Bs).

utf8_decode_non_ascii([], Codes) :- Codes = [].
utf8_decode_non_ascii([B|Bs], [C|Cs]) :-
    utf8_character(B, Bs, C, Rest),
    utf8_decode_non_ascii(Rest, Cs).
utf8_decode_non_ascii(_, _) :- protocol_error(invalid_utf8).

utf8_character(B, Bs, B, Bs) :- B =< 127, !.
utf8_character(B, Bs, C, Rest) :- B >= 194, B =< 223, !,
    continuation(Bs, B2, Rest),
    C is ((B /\ 31) << 6) \/ (B2 /\ 63).
utf8_character(B, Bs, C, Rest) :- B >= 224, B =< 239, !,
    continuation(Bs, B2, R1), continuation(R1, B3, Rest),
    C is ((B /\ 15) << 12) \/ ((B2 /\ 63) << 6) \/ (B3 /\ 63),
    C >= 2048, (C < 55296 ; C > 57343), !.
utf8_character(B, Bs, C, Rest) :- B >= 240, B =< 244, !,
    continuation(Bs, B2, R1), continuation(R1, B3, R2),
    continuation(R2, B4, Rest),
    C is ((B /\ 7) << 18) \/ ((B2 /\ 63) << 12) \/
         ((B3 /\ 63) << 6) \/ (B4 /\ 63),
    C >= 65536, C =< 1114111, !.
utf8_character(_, _, _, _) :- protocol_error(invalid_utf8).

continuation([B|Bs], B, Bs) :- B >= 128, B =< 191, !.
continuation(_, _, _) :- protocol_error(invalid_utf8).


                 /*******************************
                 *       URL AND RANDOMNESS     *
                 *******************************/

ws_url(URL, Scheme, Host, Port, Path) :-
    atom(URL), websocket_scheme(URL, Scheme, Rest), !,
    ( sub_atom(Rest, Slash, 1, _, '/') ->
        sub_atom(Rest, 0, Slash, _, Authority),
        sub_atom(Rest, Slash, _, 0, Path)
    ; Authority = Rest, Path = '/'
    ),
    ( sub_atom(Authority, Colon, 1, _, ':') ->
        sub_atom(Authority, 0, Colon, _, Host),
        Start is Colon + 1, sub_atom(Authority, Start, _, 0, PortAtom),
        atom_number(PortAtom, Port)
    ; Host = Authority, websocket_default_port(Scheme, Port)
    ),
    Host \== ''.
ws_url(URL, _, _, _, _) :-
    throw(error(domain_error(websocket_url, URL), http_open_websocket/3)).

websocket_scheme(URL, ws, Rest) :- atom_concat('ws://', Rest, URL), !.
websocket_scheme(URL, wss, Rest) :- atom_concat('wss://', Rest, URL).

websocket_default_port(ws, 80).
websocket_default_port(wss, 443).

websocket_client_socket_options(ws, _, [type(binary)]).
websocket_client_socket_options(wss, Options, SocketOptions) :-
    ( memberchk(certfile(Certificate), Options) ->
        SocketOptions = [ssl(true),certfile(Certificate),type(binary)]
    ; memberchk(tls_certificate(Certificate), Options) ->
        SocketOptions = [ssl(true),certfile(Certificate),type(binary)]
    ; SocketOptions = [ssl(true),type(binary)]
    ).

websocket_server_socket_options(Options, SocketOptions) :-
    ( memberchk(ssl(true), Options) ->
        SocketOptions0 = [ssl(true)]
    ; SocketOptions0 = []
    ),
    copy_socket_option(keyfile, Options, SocketOptions0, SocketOptions1),
    copy_socket_option(certfile, Options, SocketOptions1, SocketOptions2),
    append(SocketOptions2, [type(binary)], SocketOptions).

copy_socket_option(Name, Options, Input, Output) :-
    Option =.. [Name, Value],
    ( memberchk(Option, Options) -> OutputOption =.. [Name, Value],
      append(Input, [OutputOption], Output)
    ; Output = Input
    ).

random_bytes(N, Bytes) :- crypto_n_random_bytes(N, Bytes).

                 /*******************************
                 *       BASE64 AND SHA-1       *
                 *******************************/

websocket_accept(Key, Accept) :-
    predicate_property(sha_hash(_,_,_), built_in), !,
    atom_concat(Key, '258EAFA5-E914-47DA-95CA-C5AB0DC85B11', Input),
    atom_chars(Input, Chars), sha_hash(Chars, Digest, []),
    base64_encode(Digest, Accept).
websocket_accept(Key, Accept) :-
    atom_codes(Key, KeyCodes),
    atom_codes('258EAFA5-E914-47DA-95CA-C5AB0DC85B11', Guid),
    append(KeyCodes, Guid, Input), sha1(Input, Digest),
    base64_encode(Digest, Accept).

base64_encode(Bytes, Atom) :-
    base64_codes(Bytes, Codes), atom_codes(Atom, Codes).

base64_codes([], []).
base64_codes([A], [C1,C2,0'=,0'=]) :- !,
    I1 is A >> 2, I2 is (A /\ 3) << 4,
    b64_char(I1,C1), b64_char(I2,C2).
base64_codes([A,B], [C1,C2,C3,0'=]) :- !,
    I1 is A >> 2, I2 is ((A /\ 3) << 4) \/ (B >> 4),
    I3 is (B /\ 15) << 2,
    b64_char(I1,C1), b64_char(I2,C2), b64_char(I3,C3).
base64_codes([A,B,C|Rest], [C1,C2,C3,C4|Codes]) :-
    I1 is A >> 2, I2 is ((A /\ 3) << 4) \/ (B >> 4),
    I3 is ((B /\ 15) << 2) \/ (C >> 6), I4 is C /\ 63,
    b64_char(I1,C1), b64_char(I2,C2), b64_char(I3,C3), b64_char(I4,C4),
    base64_codes(Rest, Codes).

b64_char(I, C) :-
    ( I < 26 -> C is 65 + I
    ; I < 52 -> C is 97 + I - 26
    ; I < 62 -> C is 48 + I - 52
    ; I =:= 62 -> C = 43
    ; C = 47
    ).

sha1(Bytes, Digest) :-
    length(Bytes, Len), BitLen is Len * 8,
    append(Bytes, [128], P0), sha1_zero_pad(P0, P1),
    uint_bytes(8, BitLen, Tail), append(P1, Tail, Padded),
    sha1_blocks(Padded, 0x67452301, 0xEFCDAB89, 0x98BADCFE,
                0x10325476, 0xC3D2E1F0, H0,H1,H2,H3,H4),
    uint_bytes(4,H0,D0), uint_bytes(4,H1,D1), uint_bytes(4,H2,D2),
    uint_bytes(4,H3,D3), uint_bytes(4,H4,D4),
    append([D0,D1,D2,D3,D4], Digest).

sha1_zero_pad(Bytes, Padded) :-
    length(Bytes, N), ( N mod 64 =:= 56 -> Padded = Bytes
    ; append(Bytes, [0], More), sha1_zero_pad(More, Padded) ).

sha1_blocks([], A,B,C,D,E, A,B,C,D,E).
sha1_blocks(Bytes, A0,B0,C0,D0,E0, A,B,C,D,E) :-
    take_n(64, Bytes, Block, Rest), words16(Block, W16),
    extend_words(16, W16, Words),
    sha1_rounds(0, Words, A0,B0,C0,D0,E0, RA,RB,RC,RD,RE),
    add32(A0,RA,A1), add32(B0,RB,B1), add32(C0,RC,C1),
    add32(D0,RD,D1), add32(E0,RE,E1),
    sha1_blocks(Rest,A1,B1,C1,D1,E1,A,B,C,D,E).

words16([], []).
words16([A,B,C,D|Bs], [W|Ws]) :-
    W is (A<<24) \/ (B<<16) \/ (C<<8) \/ D, words16(Bs, Ws).

extend_words(80, W, W) :- !.
extend_words(I, W0, W) :-
    A is I-3, B is I-8, C is I-14, D is I-16,
    nth0(A,W0,W3), nth0(B,W0,W8), nth0(C,W0,W14), nth0(D,W0,W16),
    X is xor(W3,xor(W8,xor(W14,W16))), rol32(X,1,WN),
    append(W0,[WN],W1), I1 is I+1, extend_words(I1,W1,W).

sha1_rounds(80, _, A,B,C,D,E, A,B,C,D,E) :- !.
sha1_rounds(I, W, A0,B0,C0,D0,E0, A,B,C,D,E) :-
    sha1_fk(I,B0,C0,D0,F,K), nth0(I,W,WI), rol32(A0,5,AR),
    add32_5(AR,F,E0,K,WI,T), rol32(B0,30,BR), I1 is I+1,
    sha1_rounds(I1,W,T,A0,BR,C0,D0,A,B,C,D,E).

sha1_fk(I,B,C,D,F,0x5A827999) :- I < 20, !, F is (B /\ C) \/ ((\ B) /\ D).
sha1_fk(I,B,C,D,F,0x6ED9EBA1) :- I < 40, !, F is xor(B,xor(C,D)).
sha1_fk(I,B,C,D,F,0x8F1BBCDC) :- I < 60, !, F is (B /\ C) \/ (B /\ D) \/ (C /\ D).
sha1_fk(_,B,C,D,F,0xCA62C1D6) :- F is xor(B,xor(C,D)).

add32(A,B,R) :- R is (A+B) /\ 0xffffffff.
add32_5(A,B,C,D,E,R) :- R is (A+B+C+D+E) /\ 0xffffffff.
rol32(X,N,R) :- R is ((X<<N) \/ ((X /\ 0xffffffff)>>(32-N))) /\ 0xffffffff.

uint_bytes(N, Value, Bytes) :- uint_bytes_(N, Value, Bytes).
uint_bytes_(0, _, []) :- !.
uint_bytes_(N, Value, [B|Bs]) :-
    Shift is (N-1)*8, B is (Value>>Shift) /\ 255,
    N1 is N-1, uint_bytes_(N1,Value,Bs).

take_n(0, Rest, [], Rest) :- !.
take_n(N, [X|Xs], [X|Ys], Rest) :- N1 is N-1, take_n(N1,Xs,Ys,Rest).
