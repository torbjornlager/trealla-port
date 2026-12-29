// SPDX-License-Identifier: MIT
// Web Prolog port builtin for Trealla 4.2.12. Uses the framing primitives
// from Trealla Prolog, Copyright (c) 2020 Andrew George Davison (MIT).
// Compile the original translation unit once, unchanged, in this object.
#include "bif_websocket.c"

static int wp_message_too_large(query *q, ws_state *ws, uint64_t total)
{
    ws->broken = true;
    cell size;
    make_uint(&size, total);
    throw_error(q, &size, q->st.cur_ctx, "resource_error", "max_message_size");
    return WS_STOP;
}

// Prefetch through the next final data or control header. Leave it in place
// for the ordinary reader. Only non-final frames need to be assembled here:
// the ordinary reader would otherwise hide the following continuation header.
static int wp_prefetch(query *q, stream *str, ws_state *ws, uint64_t limit,
                       const char **error)
{
    // A replacement reader can lower the limit while the peer is idle.
    // Check completed fragments before touching the next header or control.
    if (ws->msg_len > limit && !ws->broken)
        return wp_message_too_large(q, ws, ws->msg_len);

    while (!ws->broken) {
        while (ws->hdr_len < ws_header_len(ws)) {
            size_t got;
            int rc = ws_recv(q, str, ws, ws->hdr + ws->hdr_len,
                             ws_header_len(ws) - ws->hdr_len, &got);
            if (rc != WS_OK)
                return rc;
            ws->hdr_len += got;
        }

        if (!ws->in_payload) {
            *error = ws_parse_header(ws);
            if (*error)
                return WS_OK;
        }
        unsigned tag = ws->hdr[1] & 127;
        bool control = ws->opcode & 8;
        if (tag == 126 && ws->len < 126)
            *error = "non_minimal_length";
        else if (tag == 127 && ws->len < 65536)
            *error = "invalid_64_bit_length";
        else if (ws->len > limit)
            *error = "payload_too_large";
        if (*error)
            return WS_OK;
        if (control)
            return WS_OK;

        uint64_t total = ws->msg_len + ws->len;
        if (total > limit || total > ws->max_size || total >= SIZE_MAX)
            return wp_message_too_large(q, ws, total);
        if (ws->fin)
            return WS_OK;

        if (!ws->in_payload) {
            if (total + 1 > ws->msg_cap) {
                char *buf = TPL_realloc(ws->msg, total + 1);
                if (!buf) {
                    ws->broken = true;
                    throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
                    return WS_STOP;
                }
                ws->msg = buf;
                ws->msg_cap = total + 1;
            }
            ws->in_payload = true;
            ws->got = 0;
        }

        uint8_t *dst = (uint8_t *)ws->msg + ws->msg_len;
        while (ws->got < ws->len) {
            size_t got;
            int rc = ws_recv(q, str, ws, dst + ws->got, ws->len - ws->got, &got);
            if (rc != WS_OK)
                return rc;
            ws->got += got;
        }
        if (ws->masked) {
            for (size_t i = 0; i < ws->len; i++)
                dst[i] ^= ws->key[i & 3];
        }
        if (ws->opcode != WS_CONTINUATION)
            ws->msg_opcode = ws->opcode;
        ws->msg_len = total;
        ws->in_payload = false;
        ws->hdr_len = 0;
    }
    return WS_OK;
}

static bool wp_ws_read(query *q)
{
    GET_FIRST_ARG(s,stream_or_alias);
    GET_NEXT_ARG(op,var);
    GET_NEXT_ARG(code,var);
    GET_NEXT_ARG(data,var);
    GET_NEXT_ARG(limit,integer);
    if (!is_smallint(limit) || get_smallint(limit) < 0)
        return throw_error(q, limit, limit_ctx, "domain_error", "max_message_size");

    stream *str;
    ws_state *ws = ws_get(q, s, s_ctx, &str, false);
    if (!ws)
        return false;
    ws_unpark(q, ws, false);
    acquire_lock(&ws->io_lock);
    bool busy = ws->reader && ws->reader != q;
    if (!busy)
        ws->reader = q;
    release_lock(&ws->io_lock);
    if (busy) {
        ws_unref(q->pl, ws);
        return throw_error(q, s, s_ctx, "permission_error", "input,busy_stream");
    }

    const char *why = NULL;
    int rc = wp_prefetch(q, str, ws, get_smallint(limit), &why);
    if (rc == WS_STOP) {
        if (!q->did_throw && q->is_task)
            ws_park(q, ws);
        else {
            ws_end_read(ws);
            ws_unref(q->pl, ws);
        }
        return false;
    }
    if (rc == WS_EOF) {
        ws->broken = true;
        if (ws->hdr_len)
            why = "unexpected_eof";
    }
    if (why) {
        ws->broken = true;
        ws_end_read(ws);
        ws_unref(q->pl, ws);
        cell failure, zero, reason;
        make_atom(&failure, new_atom(q->pl, "error"));
        make_int(&zero, 0);
        make_atom(&reason, new_atom(q->pl, why));
        return unify(q, op, op_ctx, &failure, q->st.cur_ctx) &&
               unify(q, code, code_ctx, &zero, q->st.cur_ctx) &&
               unify(q, data, data_ctx, &reason, q->st.cur_ctx);
    }

    // Same query and first four arguments. The reader reservation remains
    // held across handoff; the stock predicate releases or parks it.
    bool ok = bif_sys_ws_read_4(q);
    ws_unref(q->pl, ws);
    return ok;
}

static builtins wp_bifs[] = {
    {"$wp_ws_read", 5, wp_ws_read, "+stream,-atom,-integer,-string,+integer", false, false, BLAH},
    {0}
};
builtins *g_port_bif_tables[] = {wp_bifs, NULL};
