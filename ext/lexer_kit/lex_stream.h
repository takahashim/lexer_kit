#ifndef LEX_STREAM_H
#define LEX_STREAM_H

#include "lexer_kit_ext.h"

/* LexStream native structure */
typedef struct {
    int32_t *data;        /* Flat array: [token_id0, start0, len0, token_id1, ...] */
    size_t count;         /* Number of tokens */
    size_t index;         /* Current token index */
    VALUE program;        /* Reference to CompiledProgram */
    VALUE token_names;    /* Cached token name array */
    VALUE original_input; /* Original input (preserves encoding) */
    VALUE source;         /* Reference to Core::Source */
    int error_token_id;   /* Error token ID for quick check */
} lkt_stream_t;

/* Ruby type data for GC */
extern const rb_data_type_t lkt_stream_type;

/* Initialize LexStreamNative class */
void Init_lex_stream(VALUE mLexerKit);

#endif /* LEX_STREAM_H */
