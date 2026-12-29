% SPDX-License-Identifier: MIT
:- module(runtime_text, [packed_string/1]).

% Trealla 4 renamed the representation test. Keep ordinary lists distinct
% from packed strings even if their elements are one-character atoms.
:- if(predicate_property('$string'(_), built_in)).
packed_string(Text) :- '$string'(Text).
:- else.
packed_string(Text) :- string(Text).
:- endif.
