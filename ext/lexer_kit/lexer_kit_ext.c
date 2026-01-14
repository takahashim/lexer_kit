/*
 * LexerKit C Extension
 *
 * High-performance VM for executing compiled lexer programs.
 * The hot path (lex loop) is entirely in C with zero Ruby object allocation.
 */

#include "lexer_kit_ext.h"
#include "lex_stream.h"

/* Ruby module/class handles */
static VALUE mLexerKit;
static VALUE mLexerKitIR;
static VALUE mNative;
static VALUE cNativeHandle;

/* Forward declarations */
static void lkt_compiled_free(void *ptr);
static size_t lkt_compiled_memsize(const void *ptr);

/* Ruby TypedData for native handle */
const rb_data_type_t lkt_compiled_type = {
    .wrap_struct_name = "LexerKit::IR::NativeHandle",
    .function = {
        .dmark = NULL,
        .dfree = lkt_compiled_free,
        .dsize = lkt_compiled_memsize,
    },
    .data = NULL,
    .flags = RUBY_TYPED_FREE_IMMEDIATELY | RUBY_TYPED_FROZEN_SHAREABLE,
};

static void lkt_compiled_free(void *ptr) {
    lkt_compiled_t *prog = (lkt_compiled_t *)ptr;
    if (!prog) return;

    if (prog->instructions) xfree(prog->instructions);

    for (uint16_t i = 0; i < prog->dfa_count; i++) {
        if (prog->dfa_tables[i].byte_class) xfree(prog->dfa_tables[i].byte_class);
        if (prog->dfa_tables[i].transitions) xfree(prog->dfa_tables[i].transitions);
        if (prog->dfa_tables[i].accept_tokens) xfree(prog->dfa_tables[i].accept_tokens);
    }
    if (prog->dfa_tables) xfree(prog->dfa_tables);

    if (prog->jump_tables) xfree(prog->jump_tables);

    for (uint16_t i = 0; i < prog->keyword_count; i++) {
        for (uint16_t j = 0; j < prog->keyword_tables[i].entry_count; j++) {
            if (prog->keyword_tables[i].entries[j].keyword)
                xfree(prog->keyword_tables[i].entries[j].keyword);
        }
        if (prog->keyword_tables[i].entries) xfree(prog->keyword_tables[i].entries);
    }
    if (prog->keyword_tables) xfree(prog->keyword_tables);

    for (uint16_t i = 0; i < prog->constant_pool.count; i++) {
        if (prog->constant_pool.entries[i]) xfree(prog->constant_pool.entries[i]);
    }
    if (prog->constant_pool.entries) xfree(prog->constant_pool.entries);
    if (prog->constant_pool.lengths) xfree(prog->constant_pool.lengths);

    if (prog->modes) xfree(prog->modes);

    xfree(prog);
}

static size_t lkt_compiled_memsize(const void *ptr) {
    const lkt_compiled_t *prog = (const lkt_compiled_t *)ptr;
    if (!prog) return 0;

    size_t size = sizeof(lkt_compiled_t);
    size += prog->instr_count * sizeof(lkt_instruction_t);

    for (uint16_t i = 0; i < prog->dfa_count; i++) {
        size += 256; /* byte_class */
        size += prog->dfa_tables[i].state_count * prog->dfa_tables[i].class_count * 2;
        size += prog->dfa_tables[i].state_count * 2; /* accept_tokens */
    }

    return size;
}

/*
 * Ruby Interface
 */

/* Instance variable ID for native handle */
static ID id_native_handle;

/* Ruby method: compiled.lex_native(bytes) { |tok, start, len| } */
static VALUE rb_compiled_lex_native(VALUE self, VALUE rb_bytes) {
    VALUE handle = rb_ivar_get(self, id_native_handle);
    if (NIL_P(handle)) {
        rb_raise(rb_eRuntimeError, "Native program not loaded - call load_native! first");
    }

    lkt_compiled_t *prog;
    TypedData_Get_Struct(handle, lkt_compiled_t, &lkt_compiled_type, prog);

    if (!prog) {
        rb_raise(rb_eRuntimeError, "Native program data is corrupted");
    }

    StringValue(rb_bytes);
    const uint8_t *bytes = (const uint8_t *)RSTRING_PTR(rb_bytes);
    size_t len = (size_t)RSTRING_LEN(rb_bytes);

    lkt_vm_t vm;
    lkt_vm_init(&vm, prog, bytes, len);

    uint16_t tok;
    size_t start, length;

    while (1) {
        int result = lkt_vm_step(&vm, &tok, &start, &length);
        if (result < 0) break;
        if (result > 0) {
            /* Skip empty tokens (length == 0) unless token_id is non-zero */
            if (length > 0 || tok != 0) {
                rb_yield_values(3, INT2FIX(tok), SIZET2NUM(start), SIZET2NUM(length));
            }
        }
    }

    return Qnil;
}

/* Ruby method: compiled.native_loaded? */
static VALUE rb_compiled_native_loaded_p(VALUE self) {
    VALUE handle = rb_ivar_get(self, id_native_handle);
    return NIL_P(handle) ? Qfalse : Qtrue;
}

/*
 * New Ruby-based loading (replaces binary parsing)
 */

/* Helper: read big-endian u16 from packed string with bounds check */
static inline uint16_t unpack_u16_safe(const uint8_t *data, size_t idx, size_t len) {
    size_t off = idx * 2;
    if (off + 2 > len) {
        rb_raise(rb_eArgError, "packed data too short at index %zu", idx);
    }
    return ((uint16_t)data[off] << 8) | data[off + 1];
}

/* Helper: read big-endian u32 from packed string with bounds check */
static inline uint32_t unpack_u32_safe(const uint8_t *data, size_t idx, size_t len) {
    size_t off = idx * 4;
    if (off + 4 > len) {
        rb_raise(rb_eArgError, "packed data too short at index %zu", idx);
    }
    return ((uint32_t)data[off] << 24) | ((uint32_t)data[off + 1] << 16) |
           ((uint32_t)data[off + 2] << 8) | data[off + 3];
}

/* Context for protected loading */
typedef struct {
    VALUE self;
    VALUE rb_data;
    lkt_compiled_t *prog;
} lkt_load_context_t;

/* Internal loading function - may raise exceptions */
static VALUE load_from_ruby_internal(VALUE arg) {
    lkt_load_context_t *ctx = (lkt_load_context_t *)arg;
    VALUE rb_data = ctx->rb_data;
    lkt_compiled_t *prog = ctx->prog;

    /* Instructions */
    VALUE rb_instructions = rb_hash_aref(rb_data, ID2SYM(rb_intern("instructions")));
    StringValue(rb_instructions);
    const uint8_t *instr_data = (const uint8_t *)RSTRING_PTR(rb_instructions);
    size_t instr_bytes = (size_t)RSTRING_LEN(rb_instructions);
    uint32_t instr_count = (uint32_t)(instr_bytes / 4);

    prog->instr_count = instr_count;
    prog->instructions = ALLOC_N(lkt_instruction_t, instr_count > 0 ? instr_count : 1);
    for (uint32_t i = 0; i < instr_count; i++) {
        prog->instructions[i].opcode = instr_data[i * 4];
        prog->instructions[i].arg_hi = instr_data[i * 4 + 1];
        prog->instructions[i].arg_mid = instr_data[i * 4 + 2];
        prog->instructions[i].arg_lo = instr_data[i * 4 + 3];
    }

    /* DFA tables */
    VALUE rb_dfas = rb_hash_aref(rb_data, ID2SYM(rb_intern("dfa_tables")));
    Check_Type(rb_dfas, T_ARRAY);
    uint16_t dfa_count = (uint16_t)RARRAY_LEN(rb_dfas);
    prog->dfa_count = dfa_count;
    prog->dfa_tables = ALLOC_N(lkt_dfa_table_t, dfa_count > 0 ? dfa_count : 1);
    memset(prog->dfa_tables, 0, sizeof(lkt_dfa_table_t) * (dfa_count > 0 ? dfa_count : 1));

    for (uint16_t i = 0; i < dfa_count; i++) {
        VALUE rb_dfa = rb_ary_entry(rb_dfas, i);
        Check_Type(rb_dfa, T_HASH);
        lkt_dfa_table_t *dfa = &prog->dfa_tables[i];

        dfa->state_count = (uint16_t)NUM2INT(rb_hash_aref(rb_dfa, ID2SYM(rb_intern("state_count"))));
        dfa->class_count = (uint16_t)NUM2INT(rb_hash_aref(rb_dfa, ID2SYM(rb_intern("class_count"))));

        /* Integer overflow check */
        size_t trans_size = (size_t)dfa->state_count * dfa->class_count;
        if (dfa->state_count > 0 && trans_size / dfa->state_count != dfa->class_count) {
            rb_raise(rb_eArgError, "DFA transition table size overflow");
        }

        /* Byte class - validate size */
        VALUE rb_byte_class = rb_hash_aref(rb_dfa, ID2SYM(rb_intern("byte_class")));
        StringValue(rb_byte_class);
        if (RSTRING_LEN(rb_byte_class) < 256) {
            rb_raise(rb_eArgError, "byte_class must be 256 bytes");
        }
        dfa->byte_class = ALLOC_N(uint8_t, 256);
        memcpy(dfa->byte_class, RSTRING_PTR(rb_byte_class), 256);

        /* Transitions - validate size */
        VALUE rb_trans = rb_hash_aref(rb_dfa, ID2SYM(rb_intern("transitions")));
        StringValue(rb_trans);
        size_t trans_bytes = (size_t)RSTRING_LEN(rb_trans);
        if (trans_bytes < trans_size * 2) {
            rb_raise(rb_eArgError, "transitions data too short");
        }
        dfa->transitions = ALLOC_N(uint16_t, trans_size > 0 ? trans_size : 1);
        const uint8_t *trans_data = (const uint8_t *)RSTRING_PTR(rb_trans);
        for (size_t j = 0; j < trans_size; j++) {
            dfa->transitions[j] = unpack_u16_safe(trans_data, j, trans_bytes);
        }

        /* Accept tokens */
        VALUE rb_accept = rb_hash_aref(rb_dfa, ID2SYM(rb_intern("accept_tokens")));
        StringValue(rb_accept);
        size_t accept_bytes = (size_t)RSTRING_LEN(rb_accept);
        if (accept_bytes < dfa->state_count * 2) {
            rb_raise(rb_eArgError, "accept_tokens must have state_count entries");
        }
        dfa->accept_tokens = ALLOC_N(uint16_t, dfa->state_count > 0 ? dfa->state_count : 1);
        const uint8_t *accept_data = (const uint8_t *)RSTRING_PTR(rb_accept);
        for (uint16_t j = 0; j < dfa->state_count; j++) {
            dfa->accept_tokens[j] = unpack_u16_safe(accept_data, j, accept_bytes);
        }
    }

    /* Jump tables - dense 256-entry lookup */
    VALUE rb_jumps = rb_hash_aref(rb_data, ID2SYM(rb_intern("jump_tables")));
    Check_Type(rb_jumps, T_ARRAY);
    uint16_t jump_count = (uint16_t)RARRAY_LEN(rb_jumps);
    prog->jump_count = jump_count;
    prog->jump_tables = ALLOC_N(lkt_jump_table_t, jump_count > 0 ? jump_count : 1);

    for (uint16_t i = 0; i < jump_count; i++) {
        VALUE rb_jt = rb_ary_entry(rb_jumps, i);
        Check_Type(rb_jt, T_HASH);
        lkt_jump_table_t *jt = &prog->jump_tables[i];

        /* Load pre-built dense lookup table */
        VALUE rb_lookup = rb_hash_aref(rb_jt, ID2SYM(rb_intern("lookup")));
        StringValue(rb_lookup);
        size_t lookup_bytes = (size_t)RSTRING_LEN(rb_lookup);
        if (lookup_bytes < 256 * 4) {
            rb_raise(rb_eArgError, "jump table lookup must be 1024 bytes");
        }
        const uint8_t *lookup_data = (const uint8_t *)RSTRING_PTR(rb_lookup);
        for (int j = 0; j < 256; j++) {
            jt->lookup[j] = unpack_u32_safe(lookup_data, j, lookup_bytes);
        }

        /* Load default offset for EOF case */
        VALUE rb_default = rb_hash_aref(rb_jt, ID2SYM(rb_intern("default_offset")));
        jt->default_offset = NIL_P(rb_default) ? 0 : (uint32_t)FIX2UINT(rb_default);
    }

    /* Keyword tables */
    VALUE rb_keywords = rb_hash_aref(rb_data, ID2SYM(rb_intern("keyword_tables")));
    Check_Type(rb_keywords, T_ARRAY);
    uint16_t keyword_count = (uint16_t)RARRAY_LEN(rb_keywords);
    prog->keyword_count = keyword_count;
    prog->keyword_tables = ALLOC_N(lkt_keyword_table_t, keyword_count > 0 ? keyword_count : 1);
    memset(prog->keyword_tables, 0, sizeof(lkt_keyword_table_t) * (keyword_count > 0 ? keyword_count : 1));

    for (uint16_t i = 0; i < keyword_count; i++) {
        VALUE rb_kt = rb_ary_entry(rb_keywords, i);
        Check_Type(rb_kt, T_HASH);
        lkt_keyword_table_t *kt = &prog->keyword_tables[i];

        kt->base_token_id = (uint16_t)NUM2INT(rb_hash_aref(rb_kt, ID2SYM(rb_intern("base_token_id"))));

        VALUE rb_kw_entries = rb_hash_aref(rb_kt, ID2SYM(rb_intern("keywords")));
        Check_Type(rb_kw_entries, T_ARRAY);
        uint16_t entry_count = (uint16_t)RARRAY_LEN(rb_kw_entries);
        kt->entry_count = entry_count;
        kt->entries = ALLOC_N(lkt_keyword_entry_t, entry_count > 0 ? entry_count : 1);
        memset(kt->entries, 0, sizeof(lkt_keyword_entry_t) * (entry_count > 0 ? entry_count : 1));

        for (uint16_t j = 0; j < entry_count; j++) {
            VALUE rb_entry = rb_ary_entry(rb_kw_entries, j);
            Check_Type(rb_entry, T_ARRAY);
            VALUE rb_key = rb_ary_entry(rb_entry, 0);
            VALUE rb_token_id = rb_ary_entry(rb_entry, 1);
            StringValue(rb_key);

            size_t key_len = (size_t)RSTRING_LEN(rb_key);
            if (key_len > UINT16_MAX) {
                rb_raise(rb_eArgError, "keyword length exceeds maximum (65535)");
            }
            kt->entries[j].keyword = ALLOC_N(uint8_t, key_len > 0 ? key_len : 1);
            memcpy(kt->entries[j].keyword, RSTRING_PTR(rb_key), key_len);
            kt->entries[j].keyword_len = (uint16_t)key_len;
            kt->entries[j].token_id = (uint16_t)NUM2INT(rb_token_id);
        }
    }

    /* Constant pool */
    VALUE rb_pool = rb_hash_aref(rb_data, ID2SYM(rb_intern("constant_pool")));
    Check_Type(rb_pool, T_ARRAY);
    uint16_t const_count = (uint16_t)RARRAY_LEN(rb_pool);
    prog->constant_pool.count = const_count;
    prog->constant_pool.entries = ALLOC_N(uint8_t*, const_count > 0 ? const_count : 1);
    prog->constant_pool.lengths = ALLOC_N(uint16_t, const_count > 0 ? const_count : 1);
    memset(prog->constant_pool.entries, 0, sizeof(uint8_t*) * (const_count > 0 ? const_count : 1));

    for (uint16_t i = 0; i < const_count; i++) {
        VALUE rb_entry = rb_ary_entry(rb_pool, i);
        StringValue(rb_entry);
        size_t entry_len = (size_t)RSTRING_LEN(rb_entry);
        if (entry_len > UINT16_MAX) {
            rb_raise(rb_eArgError, "constant pool entry length exceeds maximum (65535)");
        }
        prog->constant_pool.entries[i] = ALLOC_N(uint8_t, entry_len > 0 ? entry_len : 1);
        memcpy(prog->constant_pool.entries[i], RSTRING_PTR(rb_entry), entry_len);
        prog->constant_pool.lengths[i] = (uint16_t)entry_len;
    }

    /* Modes - only store offsets, names not needed at runtime */
    VALUE rb_modes = rb_hash_aref(rb_data, ID2SYM(rb_intern("modes")));
    Check_Type(rb_modes, T_ARRAY);
    uint16_t mode_count = (uint16_t)RARRAY_LEN(rb_modes);
    prog->mode_count = mode_count;
    prog->modes = ALLOC_N(lkt_mode_t, mode_count > 0 ? mode_count : 1);
    prog->default_mode_offset = 0;

    for (uint16_t i = 0; i < mode_count; i++) {
        VALUE rb_mode = rb_ary_entry(rb_modes, i);
        Check_Type(rb_mode, T_ARRAY);
        VALUE rb_name = rb_ary_entry(rb_mode, 0);
        VALUE rb_offset = rb_ary_entry(rb_mode, 1);
        StringValue(rb_name);

        prog->modes[i].start_offset = (uint32_t)NUM2UINT(rb_offset);

        /* Check for default mode */
        size_t name_len = (size_t)RSTRING_LEN(rb_name);
        if (name_len == 7 && memcmp(RSTRING_PTR(rb_name), "default", 7) == 0) {
            prog->default_mode_offset = prog->modes[i].start_offset;
        }
    }

    return Qnil;  /* Success */
}

/*
 * LexerKit::VM module methods
 */

static VALUE mVM;

/* Context for rb_vm_run_dfa with rb_protect */
typedef struct {
    VALUE rb_dfa;
    VALUE rb_input;
    VALUE rb_start;
    uint16_t *transitions;
    uint16_t *accept_tokens;
    uint16_t state_count;
    uint16_t class_count;
    uint8_t byte_class[256];
    size_t trans_size;
    const uint8_t *input;
    size_t input_len;
    size_t start;
    ssize_t match_len;
} run_dfa_context_t;

/* Internal function - may raise exceptions */
static VALUE run_dfa_internal(VALUE arg) {
    run_dfa_context_t *ctx = (run_dfa_context_t *)arg;

    /* Check for negative start */
    if (rb_respond_to(ctx->rb_start, rb_intern("negative?"))) {
        VALUE is_neg = rb_funcall(ctx->rb_start, rb_intern("negative?"), 0);
        if (RTEST(is_neg)) {
            rb_raise(rb_eArgError, "start must be non-negative");
        }
    }

    /* Extract DFA table attributes */
    VALUE rb_state_count = rb_funcall(ctx->rb_dfa, rb_intern("state_count"), 0);
    VALUE rb_class_count = rb_funcall(ctx->rb_dfa, rb_intern("class_count"), 0);
    VALUE rb_byte_class = rb_funcall(ctx->rb_dfa, rb_intern("byte_class"), 0);
    VALUE rb_transitions = rb_funcall(ctx->rb_dfa, rb_intern("transitions"), 0);
    VALUE rb_accept_states = rb_funcall(ctx->rb_dfa, rb_intern("accept_states"), 0);

    ctx->state_count = (uint16_t)NUM2INT(rb_state_count);
    ctx->class_count = (uint16_t)NUM2INT(rb_class_count);

    /* Convert byte_class array to C array */
    Check_Type(rb_byte_class, T_ARRAY);
    for (int i = 0; i < 256; i++) {
        ctx->byte_class[i] = (uint8_t)NUM2INT(rb_ary_entry(rb_byte_class, i));
    }

    /* Allocate and convert transitions array */
    Check_Type(rb_transitions, T_ARRAY);
    ctx->trans_size = (size_t)ctx->state_count * ctx->class_count;
    ctx->transitions = ALLOC_N(uint16_t, ctx->trans_size > 0 ? ctx->trans_size : 1);
    for (size_t i = 0; i < ctx->trans_size; i++) {
        ctx->transitions[i] = (uint16_t)NUM2INT(rb_ary_entry(rb_transitions, (long)i));
    }

    /* Allocate and convert accept_states hash to dense array */
    Check_Type(rb_accept_states, T_HASH);
    ctx->accept_tokens = ALLOC_N(uint16_t, ctx->state_count > 0 ? ctx->state_count : 1);
    for (uint16_t i = 0; i < ctx->state_count; i++) {
        ctx->accept_tokens[i] = DFA_NO_ACCEPT;
    }
    VALUE rb_keys = rb_funcall(rb_accept_states, rb_intern("keys"), 0);
    long keys_len = RARRAY_LEN(rb_keys);
    for (long i = 0; i < keys_len; i++) {
        VALUE rb_key = rb_ary_entry(rb_keys, i);
        VALUE rb_val = rb_hash_aref(rb_accept_states, rb_key);
        uint16_t state = (uint16_t)NUM2INT(rb_key);
        if (state < ctx->state_count) {
            ctx->accept_tokens[state] = (uint16_t)NUM2INT(rb_val);
        }
    }

    /* Get input and start */
    StringValue(ctx->rb_input);
    ctx->input = (const uint8_t *)RSTRING_PTR(ctx->rb_input);
    ctx->input_len = (size_t)RSTRING_LEN(ctx->rb_input);
    ctx->start = NUM2SIZET(ctx->rb_start);

    return Qnil;
}

/* VM.run_dfa(dfa_table, input, start) -> Integer or nil */
static VALUE rb_vm_run_dfa(VALUE self, VALUE rb_dfa, VALUE rb_input, VALUE rb_start) {
    run_dfa_context_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.rb_dfa = rb_dfa;
    ctx.rb_input = rb_input;
    ctx.rb_start = rb_start;

    /* Execute with exception protection */
    int state = 0;
    rb_protect(run_dfa_internal, (VALUE)&ctx, &state);

    if (state != 0) {
        /* Exception occurred - free allocated memory */
        if (ctx.transitions) xfree(ctx.transitions);
        if (ctx.accept_tokens) xfree(ctx.accept_tokens);
        rb_jump_tag(state);
    }

    /* Check bounds */
    if (ctx.start > ctx.input_len) {
        xfree(ctx.transitions);
        xfree(ctx.accept_tokens);
        return Qnil;
    }

    /* Run DFA */
    ssize_t match_len = lkt_standalone_dfa_run(
        ctx.state_count, ctx.class_count, ctx.byte_class,
        ctx.transitions, ctx.accept_tokens,
        ctx.input + ctx.start, ctx.input_len - ctx.start
    );

    xfree(ctx.transitions);
    xfree(ctx.accept_tokens);

    /* -1 means no match, 0 means zero-length match */
    return match_len < 0 ? Qnil : SIZET2NUM((size_t)match_len);
}

/* VM.match_trie(trie_data, input, start) -> Hash or nil */
static VALUE rb_vm_match_trie(VALUE self, VALUE rb_trie, VALUE rb_input, VALUE rb_start) {
    StringValue(rb_trie);
    StringValue(rb_input);

    const uint8_t *trie_data = (const uint8_t *)RSTRING_PTR(rb_trie);
    size_t trie_len = (size_t)RSTRING_LEN(rb_trie);
    const uint8_t *input = (const uint8_t *)RSTRING_PTR(rb_input);
    size_t input_len = (size_t)RSTRING_LEN(rb_input);
    size_t start = NUM2SIZET(rb_start);

    if (start >= input_len) {
        return Qnil;
    }

    size_t match_len = 0;
    uint16_t match_order = 0;
    uint32_t match_ip = 0;

    int found = lkt_standalone_trie_run(
        trie_data, trie_len, input + start, input_len - start,
        &match_len, &match_order, &match_ip
    );

    if (!found) {
        return Qnil;
    }

    VALUE result = rb_hash_new();
    rb_hash_aset(result, ID2SYM(rb_intern("length")), SIZET2NUM(match_len));
    rb_hash_aset(result, ID2SYM(rb_intern("order")), INT2FIX(match_order));
    rb_hash_aset(result, ID2SYM(rb_intern("action_ip")), UINT2NUM(match_ip));
    return result;
}

/* VM.scan_until(input, delimiter, start) -> Integer or nil */
static VALUE rb_vm_scan_until(VALUE self, VALUE rb_input, VALUE rb_delim, VALUE rb_start) {
    StringValue(rb_input);
    StringValue(rb_delim);

    const uint8_t *input = (const uint8_t *)RSTRING_PTR(rb_input);
    size_t input_len = (size_t)RSTRING_LEN(rb_input);
    const uint8_t *delim = (const uint8_t *)RSTRING_PTR(rb_delim);
    size_t delim_len = (size_t)RSTRING_LEN(rb_delim);
    size_t start = NUM2SIZET(rb_start);

    if (start >= input_len) {
        return Qnil;
    }

    size_t pos = lkt_standalone_scan_until(
        input + start, input_len - start, delim, delim_len
    );

    /* pos == remaining means not found */
    if (pos >= input_len - start) {
        return Qnil;
    }

    return SIZET2NUM(start + pos);
}

/* VM.scan_until_escape(input, delimiter, escape, start) -> Integer or nil */
static VALUE rb_vm_scan_until_escape(VALUE self, VALUE rb_input, VALUE rb_delim,
                                      VALUE rb_escape, VALUE rb_start) {
    StringValue(rb_input);
    StringValue(rb_delim);
    StringValue(rb_escape);

    const uint8_t *input = (const uint8_t *)RSTRING_PTR(rb_input);
    size_t input_len = (size_t)RSTRING_LEN(rb_input);
    const uint8_t *delim = (const uint8_t *)RSTRING_PTR(rb_delim);
    size_t delim_len = (size_t)RSTRING_LEN(rb_delim);
    const uint8_t *escape = (const uint8_t *)RSTRING_PTR(rb_escape);
    size_t escape_len = (size_t)RSTRING_LEN(rb_escape);
    size_t start = NUM2SIZET(rb_start);

    if (start >= input_len) {
        return Qnil;
    }

    size_t result_pos = 0;
    int found = lkt_standalone_scan_until_escape(
        input + start, input_len - start,
        delim, delim_len, escape, escape_len,
        &result_pos
    );

    if (!found) {
        return Qnil;
    }

    return SIZET2NUM(start + result_pos);
}

/*
 * VM Execute Opcode Support
 *
 * Provides ability to execute individual opcodes for testing.
 * Uses table-driven dispatch via lkt_execute_opcode().
 */

/* Convert lkt_vm_t to Ruby Hash with emission info */
static VALUE vm_state_to_hash_with_emission(lkt_vm_t *vm, int return_code,
                                             lkt_emit_result_t *emit_result) {
    VALUE h = rb_hash_new();
    rb_hash_aset(h, ID2SYM(rb_intern("pos")), SIZET2NUM(vm->pos));
    rb_hash_aset(h, ID2SYM(rb_intern("mark")), SIZET2NUM(vm->mark));
    rb_hash_aset(h, ID2SYM(rb_intern("ip")), UINT2NUM(vm->ip));
    rb_hash_aset(h, ID2SYM(rb_intern("mode")), UINT2NUM(vm->mode));
    rb_hash_aset(h, ID2SYM(rb_intern("mode_sp")), UINT2NUM(vm->mode_sp));
    rb_hash_aset(h, ID2SYM(rb_intern("failed")), vm->failed ? Qtrue : Qfalse);
    rb_hash_aset(h, ID2SYM(rb_intern("last_match_len")), SIZET2NUM(vm->last_match_len));
    rb_hash_aset(h, ID2SYM(rb_intern("last_match_order")), UINT2NUM(vm->last_match_order));
    rb_hash_aset(h, ID2SYM(rb_intern("last_match_ip")), UINT2NUM(vm->last_match_ip));
    rb_hash_aset(h, ID2SYM(rb_intern("best_match_len")), SIZET2NUM(vm->best_match_len));
    rb_hash_aset(h, ID2SYM(rb_intern("best_match_order")), UINT2NUM(vm->best_match_order));
    rb_hash_aset(h, ID2SYM(rb_intern("best_match_ip")), UINT2NUM(vm->best_match_ip));
    rb_hash_aset(h, ID2SYM(rb_intern("pending_token_id")), UINT2NUM(vm->pending_token_id));
    rb_hash_aset(h, ID2SYM(rb_intern("has_pending_token")), vm->has_pending_token ? Qtrue : Qfalse);

    /* Zero-progress detection state */
    rb_hash_aset(h, ID2SYM(rb_intern("last_emit_pos")), SIZET2NUM(vm->last_emit_pos));
    rb_hash_aset(h, ID2SYM(rb_intern("zero_progress_count")), UINT2NUM(vm->zero_progress_count));

    /* Mode stack as array */
    VALUE mode_stack = rb_ary_new_capa(MAX_MODE_STACK);
    for (int i = 0; i < MAX_MODE_STACK; i++) {
        rb_ary_push(mode_stack, UINT2NUM(vm->mode_stack[i]));
    }
    rb_hash_aset(h, ID2SYM(rb_intern("mode_stack")), mode_stack);

    /* Emission info */
    if (return_code == VM_EMIT && emit_result) {
        rb_hash_aset(h, ID2SYM(rb_intern("emitted_token_id")), UINT2NUM(emit_result->token_id));
        rb_hash_aset(h, ID2SYM(rb_intern("emitted_start")), SIZET2NUM(emit_result->start));
        rb_hash_aset(h, ID2SYM(rb_intern("emitted_length")), SIZET2NUM(emit_result->length));
    } else {
        rb_hash_aset(h, ID2SYM(rb_intern("emitted_token_id")), Qnil);
        rb_hash_aset(h, ID2SYM(rb_intern("emitted_start")), Qnil);
        rb_hash_aset(h, ID2SYM(rb_intern("emitted_length")), Qnil);
    }

    /* Return code */
    VALUE rc_sym;
    switch (return_code) {
        case VM_EMIT: rc_sym = ID2SYM(rb_intern("emit")); break;
        case VM_HALT: rc_sym = ID2SYM(rb_intern("halt")); break;
        default:      rc_sym = ID2SYM(rb_intern("continue")); break;
    }
    rb_hash_aset(h, ID2SYM(rb_intern("return_code")), rc_sym);

    return h;
}

/* Restore lkt_vm_t from Ruby Hash */
static void hash_to_vm_state(VALUE h, lkt_vm_t *vm) {
    VALUE v;

    v = rb_hash_aref(h, ID2SYM(rb_intern("pos")));
    if (!NIL_P(v)) vm->pos = NUM2SIZET(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("mark")));
    if (!NIL_P(v)) vm->mark = NUM2SIZET(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("ip")));
    if (!NIL_P(v)) vm->ip = NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("mode")));
    if (!NIL_P(v)) vm->mode = (uint16_t)NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("mode_sp")));
    if (!NIL_P(v)) vm->mode_sp = (uint16_t)NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("failed")));
    if (!NIL_P(v)) vm->failed = RTEST(v) ? 1 : 0;

    v = rb_hash_aref(h, ID2SYM(rb_intern("last_match_len")));
    if (!NIL_P(v)) vm->last_match_len = NUM2SIZET(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("last_match_order")));
    if (!NIL_P(v)) vm->last_match_order = (uint16_t)NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("last_match_ip")));
    if (!NIL_P(v)) vm->last_match_ip = NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("best_match_len")));
    if (!NIL_P(v)) vm->best_match_len = NUM2SIZET(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("best_match_order")));
    if (!NIL_P(v)) vm->best_match_order = (uint16_t)NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("best_match_ip")));
    if (!NIL_P(v)) vm->best_match_ip = NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("pending_token_id")));
    if (!NIL_P(v)) vm->pending_token_id = (uint16_t)NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("has_pending_token")));
    if (!NIL_P(v)) vm->has_pending_token = RTEST(v) ? 1 : 0;

    /* Zero-progress detection state */
    v = rb_hash_aref(h, ID2SYM(rb_intern("last_emit_pos")));
    if (!NIL_P(v)) vm->last_emit_pos = NUM2SIZET(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("zero_progress_count")));
    if (!NIL_P(v)) vm->zero_progress_count = (uint16_t)NUM2UINT(v);

    v = rb_hash_aref(h, ID2SYM(rb_intern("mode_stack")));
    if (!NIL_P(v) && RB_TYPE_P(v, T_ARRAY)) {
        long len = RARRAY_LEN(v);
        if (len > MAX_MODE_STACK) len = MAX_MODE_STACK;
        for (long i = 0; i < len; i++) {
            vm->mode_stack[i] = (uint16_t)NUM2UINT(rb_ary_entry(v, i));
        }
    }
}

/* Extract lkt_compiled_t* from Ruby CompiledProgram object */
static lkt_compiled_t* get_program_ptr(VALUE rb_program) {
    if (NIL_P(rb_program)) return NULL;

    /* Get __lkt__ instance variable which holds TypedData (same as id_native_handle) */
    VALUE handle = rb_ivar_get(rb_program, id_native_handle);
    if (NIL_P(handle)) return NULL;

    lkt_compiled_t *prog;
    TypedData_Get_Struct(handle, lkt_compiled_t, &lkt_compiled_type, prog);
    return prog;
}

/* VM.execute_opcode(opcode, state_hash, input, arg, program) -> Hash */
static VALUE rb_vm_execute_opcode(VALUE self, VALUE rb_opcode, VALUE state_hash,
                                   VALUE rb_input, VALUE rb_arg, VALUE rb_program) {
    (void)self;
    Check_Type(state_hash, T_HASH);
    StringValue(rb_input);

    lkt_vm_t vm;
    memset(&vm, 0, sizeof(lkt_vm_t));
    hash_to_vm_state(state_hash, &vm);

    /* Set input */
    vm.bytes = (const uint8_t *)RSTRING_PTR(rb_input);
    vm.len = (size_t)RSTRING_LEN(rb_input);

    /* Get opcode as integer */
    int opcode = NUM2INT(rb_opcode);
    if (opcode < 0 || opcode > 255) {
        rb_raise(rb_eArgError, "Opcode must be in range 0-255, got %d", opcode);
    }

    uint32_t arg = NIL_P(rb_arg) ? 0 : NUM2UINT(rb_arg);

    /* Get program if provided */
    lkt_compiled_t *prog = get_program_ptr(rb_program);
    vm.prog = prog;

    /* Check if opcode requires a program */
    int requires_program = 0;
    switch (opcode) {
        case OP_DFA_RUN:
        case OP_DFA_RUN_IF_MATCH:
        case OP_SCAN_UNTIL:
        case OP_SCAN_INDENTED_DELIM:
        case OP_MATCH_LITERAL:
        case OP_SCAN_UNTIL_ESCAPE:
        case OP_MATCH_LITERAL_OR_JUMP:
        case OP_SWITCH_BYTE:
        case OP_KEYWORD_LOOKUP:
        case OP_LITERAL_TRIE_RUN:
        case OP_LITERAL_TRIE_COMMIT:
            requires_program = 1;
            break;
        default:
            break;
    }

    if (requires_program && !prog) {
        rb_raise(rb_eArgError, "Opcode 0x%02X requires a compiled program with load_native!",
                 (unsigned int)opcode);
    }

    /* Execute via table-driven dispatch */
    lkt_emit_result_t emit_result = {0, 0, 0};
    int return_code = lkt_execute_opcode(&vm, prog, (uint8_t)opcode, arg, &emit_result);

    return vm_state_to_hash_with_emission(&vm, return_code, &emit_result);
}

/* VM.keyword_lookup(keyword_table, matched_str) -> Integer */
static VALUE rb_vm_keyword_lookup(VALUE self, VALUE rb_table, VALUE rb_str) {
    VALUE rb_base_token_id = rb_funcall(rb_table, rb_intern("base_token_id"), 0);
    VALUE rb_keywords = rb_funcall(rb_table, rb_intern("keywords"), 0);

    uint16_t base_token_id = (uint16_t)NUM2INT(rb_base_token_id);

    /* Look up in keywords hash */
    VALUE rb_result = rb_hash_aref(rb_keywords, rb_str);
    if (!NIL_P(rb_result)) {
        return rb_result;
    }

    return INT2FIX(base_token_id);
}

/* Ruby method: compiled.load_from_ruby(data_hash) -> self */
static VALUE rb_compiled_load_from_ruby(VALUE self, VALUE rb_data) {
    Check_Type(rb_data, T_HASH);

    /* Allocate program structure */
    lkt_compiled_t *prog = ALLOC(lkt_compiled_t);
    memset(prog, 0, sizeof(lkt_compiled_t));

    /* Set up loading context */
    lkt_load_context_t ctx;
    ctx.self = self;
    ctx.rb_data = rb_data;
    ctx.prog = prog;

    /* Load with exception protection */
    int state = 0;
    rb_protect(load_from_ruby_internal, (VALUE)&ctx, &state);

    if (state != 0) {
        /* Exception occurred - free partially allocated memory */
        lkt_compiled_free(prog);
        /* Re-raise the exception */
        rb_jump_tag(state);
    }

    /* Wrap native struct in TypedData and store as instance variable */
    VALUE handle = TypedData_Wrap_Struct(cNativeHandle, &lkt_compiled_type, prog);
    rb_ivar_set(self, id_native_handle, handle);

    return self;
}

/* Initialize extension */
void Init_lexer_kit_ext(void) {
    mLexerKit = rb_define_module("LexerKit");
    mLexerKitIR = rb_define_module_under(mLexerKit, "IR");

    /* Create NativeHandle class to hold the native data */
    cNativeHandle = rb_define_class_under(mLexerKitIR, "NativeHandle", rb_cObject);
    rb_undef_alloc_func(cNativeHandle);

    /* Create Native module for mixin */
    mNative = rb_define_module_under(mLexerKitIR, "Native");

    /* Initialize instance variable ID */
    /* Note: Using non-@ name makes it inaccessible from Ruby's instance_variable_get */
    id_native_handle = rb_intern("__lkt__");

    /* Add native methods to the module */
    rb_define_method(mNative, "lex_native", rb_compiled_lex_native, 1);
    rb_define_method(mNative, "load_from_ruby", rb_compiled_load_from_ruby, 1);
    rb_define_method(mNative, "native_loaded?", rb_compiled_native_loaded_p, 0);

    /* Include Native module into CompiledProgram */
    VALUE cCompiledProgram = rb_const_get(mLexerKitIR, rb_intern("CompiledProgram"));
    rb_include_module(cCompiledProgram, mNative);

    /* Create VM module for standalone helper functions */
    mVM = rb_define_module_under(mLexerKit, "VM");
    rb_define_module_function(mVM, "native_run_dfa", rb_vm_run_dfa, 3);
    rb_define_module_function(mVM, "native_match_trie", rb_vm_match_trie, 3);
    rb_define_module_function(mVM, "native_scan_until", rb_vm_scan_until, 3);
    rb_define_module_function(mVM, "native_scan_until_escape", rb_vm_scan_until_escape, 4);
    rb_define_module_function(mVM, "native_keyword_lookup", rb_vm_keyword_lookup, 2);

    /* VM opcode testing support (always available with table-driven dispatch) */
    rb_define_module_function(mVM, "native_execute_opcode", rb_vm_execute_opcode, 5);

    /* Initialize LexStreamNative */
    Init_lex_stream(mLexerKit);
}
