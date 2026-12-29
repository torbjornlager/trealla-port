% SPDX-License-Identifier: MIT
:- module(json_wire_tests,[run/0]).
:- use_module(json_wire).

run :-
    escaped([d,'8','3',d],H),escaped([d,e,'0','0'],L),append(H,L,Pair),
    quoted(Pair,Input),decode_json_atom(Input,string(['😀'])),
    % Keys and nested arrays pass through the same scalar conversion.
    atom_chars(Object,['{','"','\\',u,d,'8','3',d,'\\',u,d,e,'0','0','"',':','[','"','\\',u,d,'8','3',d,'\\',u,d,e,'0','0','"',',','1',']','}']),
    decode_json_atom(Object,pairs([string(['😀'])-list([string(['😀']),number(1)])])),
    quoted(['\\','\\',u,d,'8','3',d],Literal),
    decode_json_atom(Literal,string(['\\',u,d,'8','3',d])),
    quoted(H,High),rejected(High),quoted(L,Low),rejected(Low),
    append(L,H,Reversed),quoted(Reversed,WrongOrder),rejected(WrongOrder),
    escaped([d,b,f,f],MaxH),escaped([d,f,f,f],MaxL),append(MaxH,MaxL,MaxPair),
    quoted(MaxPair,MaxInput),decode_json_atom(MaxInput,string([Max])),
    char_code(Max,1114111),
    append(H,[a],Broken),quoted(Broken,Bad),rejected(Bad),
    escaped(['D','8','3','D'],UpperH),escaped(['D','E','0','0'],UpperL),
    append(UpperH,UpperL,UpperPair),quoted(UpperPair,Upper),
    decode_json_atom(Upper,string(['😀'])),
    append(['{','"'|H],['"',':','0','}'],BadKeyChars),
    atom_chars(BadKey,BadKeyChars),rejected(BadKey),
    append(['[','"'|L],['"',']'],BadValueChars),
    atom_chars(BadValue,BadValueChars),rejected(BadValue),
    quoted(['\\','"','\\','\\',u,d,'8','3',d],EscapedQuote),
    decode_json_atom(EscapedQuote,string(['"','\\',u,d,'8','3',d])),
    decode_json_atom('[55296,56320]',list([number(55296),number(56320)])),
    decode_json_atom('"é"',string([e,'́'])),
    % Another fault must not mask a lone surrogate, even when
    % the parser stops before reaching the surrogate.
    rejected('[bad,"\\uDC00"]'),
    rejected('[1e9999,"\\ud800"]'),
    rejected('"\\ud83d\\ude0x"'),
    rejected('"\\\\\\ud800"'),
    \+ decode_json_atom('[bad,"\\\\ud800"]',_),
    \+ decode_json_atom('"\\uZZZZ"',_),
    \+ decode_json_atom('["\\ud83d\\ude00"] trailing',_),
    atom_codes(NulBeforeEscape,[34,0,92,117,100,99,48,48,34]),
    rejected(NulBeforeEscape),
    nested(20, Low, Deep), rejected(Deep),
    % A caller's output pattern must neither steer parsing nor trigger a
    % second parse. Retain duplicate keys, order and the JSON value types.
    Mixed='{"x":"\\ud83d\\ude00","x":[null,false,1,"\\u0061"]}',
    findall(Value, decode_json_atom(Mixed, Value), Values),
    Values == [pairs([string([x])-string(['😀']),
                      string([x])-list([null,boolean(false),number(1),string([a])])])],
    \+ decode_json_atom(Mixed, pairs([])),
    \+ decode_json_atom('true', boolean(false)),
    writeln('JSON wire Unicode scalar decoding: all regressions passed').
nested(0, Input, Input) :- !.
nested(N, Input, Output) :-
    M is N-1, atom_concat('[', Input, Left), atom_concat(Left, ']', Next),
    nested(M, Next, Output).
escaped(Hex,['\\',u|Hex]).
quoted(Chars,Atom) :- append(['"'|Chars],['"'],All),atom_chars(Atom,All).
rejected(Atom) :-
    catch((decode_json_atom(Atom,_),fail),
          error(syntax_error(json_unicode_surrogate),json_wire:decode_json_atom/2),
          true).
