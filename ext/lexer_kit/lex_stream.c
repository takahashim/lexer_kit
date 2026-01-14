/*
 * LexStreamNative - C implementation of LexStream
 *
 * Stores token data in C heap to minimize Ruby object allocation.
 * Only integers are returned from accessors (via INT2FIX).
 */

#include "lex_stream.h"

#define STRIDE 3  /* token_id, start, len per token */

/* Ruby class handle */
static VALUE cLexStreamNative;
static VALUE cSource;

/* Instance variable IDs */
static ID id_program;
static ID id_input;
static ID id_source;
static ID id_native_handle;
static ID id_token_id;
static ID id_token_names;
static ID id_line_col;

/* GC mark function */
static void lkt_stream_mark(void *ptr) {
    lkt_stream_t *stream = (lkt_stream_t *)ptr;
    if (!stream) return;
    rb_gc_mark(stream->program);
    rb_gc_mark(stream->token_names);
    rb_gc_mark(stream->original_input);
    rb_gc_mark(stream->source);
}

/* Free function */
static void lkt_stream_free(void *ptr) {
    lkt_stream_t *stream = (lkt_stream_t *)ptr;
    if (!stream) return;
    if (stream->data) xfree(stream->data);
    xfree(stream);
}

/* Memory size function */
static size_t lkt_stream_memsize(const void *ptr) {
    const lkt_stream_t *stream = (const lkt_stream_t *)ptr;
    if (!stream) return 0;
    return sizeof(lkt_stream_t) + stream->count * STRIDE * sizeof(int32_t);
}

/* Ruby TypedData */
const rb_data_type_t lkt_stream_type = {
    .wrap_struct_name = "LexerKit::LexStreamNative",
    .function = {
        .dmark = lkt_stream_mark,
        .dfree = lkt_stream_free,
        .dsize = lkt_stream_memsize,
    },
    .data = NULL,
    .flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

/* Allocate function */
static VALUE lkt_stream_alloc(VALUE klass) {
    lkt_stream_t *stream = ALLOC(lkt_stream_t);
    memset(stream, 0, sizeof(lkt_stream_t));
    return TypedData_Wrap_Struct(klass, &lkt_stream_type, stream);
}

/*
 * Initialize method
 * LexStreamNative.new(program, input)
 */
static VALUE lkt_stream_initialize(VALUE self, VALUE program, VALUE input) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    /* Store references for GC */
    stream->program = program;
    stream->token_names = rb_ivar_get(program, id_token_names);

    /* Store original input to preserve encoding */
    stream->original_input = input;

    /* Create Source with original input (Source handles both encodings) */
    stream->source = rb_class_new_instance(1, &input, cSource);

    /* Get error token ID */
    VALUE invalid_sym = ID2SYM(rb_intern("INVALID"));
    VALUE error_id = rb_funcall(program, id_token_id, 1, invalid_sym);
    stream->error_token_id = NIL_P(error_id) ? -1 : FIX2INT(error_id);

    /* Get native handle from program (stored as __lkt__ - not accessible from Ruby) */
    VALUE handle = rb_ivar_get(program, id_native_handle);
    if (NIL_P(handle)) {
        rb_raise(rb_eRuntimeError, "Native program not loaded - call load_native! first");
    }

    lkt_compiled_t *prog;
    TypedData_Get_Struct(handle, lkt_compiled_t, &lkt_compiled_type, prog);
    if (!prog) {
        rb_raise(rb_eRuntimeError, "Native program data is corrupted");
    }

    /* Lex input directly into C array - no Ruby boundary crossing */
    const uint8_t *bytes = (const uint8_t *)RSTRING_PTR(input);
    size_t len = (size_t)RSTRING_LEN(input);

    int32_t *data;
    size_t count;
    int result = lkt_lex_collect(prog, bytes, len, &data, &count);
    if (result < 0) {
        rb_raise(rb_eRuntimeError, "Lexer execution failed");
    }

    stream->data = data;
    stream->count = count;
    stream->index = 0;

    return self;
}

/* eof? */
static VALUE lkt_stream_eof_p(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);
    return stream->index >= stream->count ? Qtrue : Qfalse;
}

/* token_id */
static VALUE lkt_stream_token_id(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);
    if (stream->index >= stream->count) return Qnil;
    return INT2FIX(stream->data[stream->index * STRIDE]);
}

/* token_name([token_id]) */
static VALUE lkt_stream_token_name(int argc, VALUE *argv, VALUE self) {
    VALUE rb_tok_id;
    rb_scan_args(argc, argv, "01", &rb_tok_id);

    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    if (NIL_P(rb_tok_id)) {
        if (stream->index >= stream->count) return Qnil;
        rb_tok_id = INT2FIX(stream->data[stream->index * STRIDE]);
    }

    if (NIL_P(stream->token_names)) return Qnil;
    return rb_ary_entry(stream->token_names, FIX2INT(rb_tok_id));
}

/* start */
static VALUE lkt_stream_start(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);
    if (stream->index >= stream->count) return Qnil;
    return INT2FIX(stream->data[stream->index * STRIDE + 1]);
}

/* len */
static VALUE lkt_stream_len(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);
    if (stream->index >= stream->count) return Qnil;
    return INT2FIX(stream->data[stream->index * STRIDE + 2]);
}

/* peek_token_id(n = 1) */
static VALUE lkt_stream_peek_token_id(int argc, VALUE *argv, VALUE self) {
    VALUE rb_n;
    rb_scan_args(argc, argv, "01", &rb_n);
    int n = NIL_P(rb_n) ? 1 : FIX2INT(rb_n);

    /* Safety: reject negative offsets to prevent underflow */
    if (n < 0) {
        rb_raise(rb_eArgError, "offset must be non-negative");
    }

    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    size_t i = stream->index + (size_t)n;
    if (i >= stream->count) return Qnil;
    return INT2FIX(stream->data[i * STRIDE]);
}

/* peek_start(n = 1) */
static VALUE lkt_stream_peek_start(int argc, VALUE *argv, VALUE self) {
    VALUE rb_n;
    rb_scan_args(argc, argv, "01", &rb_n);
    int n = NIL_P(rb_n) ? 1 : FIX2INT(rb_n);

    /* Safety: reject negative offsets to prevent underflow */
    if (n < 0) {
        rb_raise(rb_eArgError, "offset must be non-negative");
    }

    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    size_t i = stream->index + (size_t)n;
    if (i >= stream->count) return Qnil;
    return INT2FIX(stream->data[i * STRIDE + 1]);
}

/* peek_len(n = 1) */
static VALUE lkt_stream_peek_len(int argc, VALUE *argv, VALUE self) {
    VALUE rb_n;
    rb_scan_args(argc, argv, "01", &rb_n);
    int n = NIL_P(rb_n) ? 1 : FIX2INT(rb_n);

    /* Safety: reject negative offsets to prevent underflow */
    if (n < 0) {
        rb_raise(rb_eArgError, "offset must be non-negative");
    }

    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    size_t i = stream->index + (size_t)n;
    if (i >= stream->count) return Qnil;
    return INT2FIX(stream->data[i * STRIDE + 2]);
}

/* peek_token_name(n = 1) */
static VALUE lkt_stream_peek_token_name(int argc, VALUE *argv, VALUE self) {
    VALUE rb_n;
    rb_scan_args(argc, argv, "01", &rb_n);
    int n = NIL_P(rb_n) ? 1 : FIX2INT(rb_n);

    if (n < 0) {
        rb_raise(rb_eArgError, "offset must be non-negative");
    }

    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    size_t i = stream->index + (size_t)n;
    if (i >= stream->count) return Qnil;
    if (NIL_P(stream->token_names)) return Qnil;
    int32_t tok_id = stream->data[i * STRIDE];
    return rb_ary_entry(stream->token_names, tok_id);
}

/* peek_text(n = 1) */
static VALUE lkt_stream_peek_text(int argc, VALUE *argv, VALUE self) {
    VALUE rb_n;
    rb_scan_args(argc, argv, "01", &rb_n);
    int n = NIL_P(rb_n) ? 1 : FIX2INT(rb_n);

    if (n < 0) {
        rb_raise(rb_eArgError, "offset must be non-negative");
    }

    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    size_t i = stream->index + (size_t)n;
    if (i >= stream->count) return Qnil;
    int32_t start = stream->data[i * STRIDE + 1];
    int32_t len = stream->data[i * STRIDE + 2];
    return rb_str_subseq(stream->original_input, start, len);
}

/* advance */
static VALUE lkt_stream_advance(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);
    /* Only advance if not already past end to prevent overflow */
    if (stream->index < stream->count) {
        stream->index++;
    }
    return self;
}

/* error?([token_id]) */
static VALUE lkt_stream_error_p(int argc, VALUE *argv, VALUE self) {
    VALUE rb_tok_id;
    rb_scan_args(argc, argv, "01", &rb_tok_id);

    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    int tok_id;
    if (NIL_P(rb_tok_id)) {
        if (stream->index >= stream->count) return Qfalse;
        tok_id = stream->data[stream->index * STRIDE];
    } else {
        tok_id = FIX2INT(rb_tok_id);
    }
    return tok_id == stream->error_token_id ? Qtrue : Qfalse;
}

/* make_token */
static VALUE lkt_stream_make_token(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    if (stream->index >= stream->count) return Qnil;

    size_t idx = stream->index * STRIDE;
    int32_t tok_id = stream->data[idx];
    int32_t start = stream->data[idx + 1];
    int32_t len = stream->data[idx + 2];

    /* Get Core::Token class */
    VALUE mCore = rb_const_get(rb_const_get(rb_cObject, rb_intern("LexerKit")), rb_intern("Core"));
    VALUE cToken = rb_const_get(mCore, rb_intern("Token"));

    /* Build kwargs */
    VALUE kwargs = rb_hash_new();
    rb_hash_aset(kwargs, ID2SYM(rb_intern("id")), INT2FIX(tok_id));
    if (NIL_P(stream->token_names)) {
        rb_hash_aset(kwargs, ID2SYM(rb_intern("name")), Qnil);
    } else {
        rb_hash_aset(kwargs, ID2SYM(rb_intern("name")), rb_ary_entry(stream->token_names, tok_id));
    }
    rb_hash_aset(kwargs, ID2SYM(rb_intern("start")), INT2FIX(start));
    rb_hash_aset(kwargs, ID2SYM(rb_intern("len")), INT2FIX(len));
    rb_hash_aset(kwargs, ID2SYM(rb_intern("source")), stream->source);
    rb_hash_aset(kwargs, ID2SYM(rb_intern("error_token_id")), INT2FIX(stream->error_token_id));

    return rb_class_new_instance_kw(1, &kwargs, cToken, RB_PASS_KEYWORDS);
}

/* text */
static VALUE lkt_stream_text(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    if (stream->index >= stream->count) return Qnil;

    size_t idx = stream->index * STRIDE;
    int32_t start = stream->data[idx + 1];
    int32_t len = stream->data[idx + 2];

    return rb_str_subseq(stream->original_input, start, len);
}

/* line_col */
static VALUE lkt_stream_line_col(VALUE self) {
    lkt_stream_t *stream;
    TypedData_Get_Struct(self, lkt_stream_t, &lkt_stream_type, stream);

    if (stream->index >= stream->count) return Qnil;

    size_t idx = stream->index * STRIDE;
    int32_t start = stream->data[idx + 1];

    return rb_funcall(stream->source, id_line_col, 1, INT2FIX(start));
}

/* Initialize LexStreamNative class */
void Init_lex_stream(VALUE mLexerKit) {
    /* Get Core::Source class */
    VALUE mCore = rb_const_get(mLexerKit, rb_intern("Core"));
    cSource = rb_const_get(mCore, rb_intern("Source"));

    /* Get LexStream base class (defined in Ruby) */
    VALUE cLexStream = rb_const_get(mLexerKit, rb_intern("LexStream"));

    /* Define LexStreamNative class inheriting from LexStream */
    cLexStreamNative = rb_define_class_under(mLexerKit, "LexStreamNative", cLexStream);
    rb_define_alloc_func(cLexStreamNative, lkt_stream_alloc);

    /* Initialize method IDs */
    id_program = rb_intern("@program");
    id_input = rb_intern("@input");
    id_source = rb_intern("@source");
    id_native_handle = rb_intern("__lkt__");  /* Same as lexer_kit_ext.c */
    id_token_id = rb_intern("token_id");
    id_token_names = rb_intern("@token_names");
    id_line_col = rb_intern("line_col");

    /* Define methods */
    rb_define_method(cLexStreamNative, "initialize", lkt_stream_initialize, 2);
    rb_define_method(cLexStreamNative, "eof?", lkt_stream_eof_p, 0);
    rb_define_method(cLexStreamNative, "token_id", lkt_stream_token_id, 0);
    rb_define_method(cLexStreamNative, "start", lkt_stream_start, 0);
    rb_define_method(cLexStreamNative, "len", lkt_stream_len, 0);
    rb_define_method(cLexStreamNative, "peek_token_id", lkt_stream_peek_token_id, -1);
    rb_define_method(cLexStreamNative, "peek_token_name", lkt_stream_peek_token_name, -1);
    rb_define_method(cLexStreamNative, "peek_start", lkt_stream_peek_start, -1);
    rb_define_method(cLexStreamNative, "peek_len", lkt_stream_peek_len, -1);
    rb_define_method(cLexStreamNative, "peek_text", lkt_stream_peek_text, -1);
    rb_define_method(cLexStreamNative, "advance", lkt_stream_advance, 0);
    rb_define_method(cLexStreamNative, "token_name", lkt_stream_token_name, -1);
    rb_define_method(cLexStreamNative, "error?", lkt_stream_error_p, -1);
    rb_define_method(cLexStreamNative, "make_token", lkt_stream_make_token, 0);
    rb_define_method(cLexStreamNative, "text", lkt_stream_text, 0);
    rb_define_method(cLexStreamNative, "line_col", lkt_stream_line_col, 0);
}
