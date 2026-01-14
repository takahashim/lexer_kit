#ifndef LEXER_KIT_EXT_H
#define LEXER_KIT_EXT_H

#include <ruby.h>
#include <stdint.h>
#include <string.h>
#include <sys/types.h>  /* for ssize_t */

/* Opcode definitions - must match lib/lexer_kit/ir/opcode.rb */
/* DFA operations */
#define OP_DFA_RUN         0x01
/* DFA_RUN_IF_MATCH: arg encoding = (dfa_id << 14) | fail_target (10+14 bits) */
#define OP_DFA_RUN_IF_MATCH 0x02

/* Delimiter/literal operations */
#define OP_SCAN_UNTIL      0x10
#define OP_SCAN_INDENTED_DELIM 0x11
#define OP_MATCH_LITERAL   0x12
#define OP_SCAN_UNTIL_ESCAPE 0x13
#define OP_MATCH_RANGE     0x14
#define OP_ADVANCE_MATCH   0x15  /* Advance pos by last_match_len */
/* MATCH_LITERAL_OR_JUMP: arg encoding = (const_id << 14) | fail_target (10+14 bits) */
#define OP_MATCH_LITERAL_OR_JUMP 0x16

/* Branch/control operations */
#define OP_SWITCH_BYTE     0x20
#define OP_JUMP            0x21
#define OP_JUMP_IF_FAIL    0x23
#define OP_JUMP_IF_EOF     0x24

/* Mode operations */
#define OP_PUSH_MODE       0x30
#define OP_POP_MODE        0x31

/* Token operations */
#define OP_EMIT            0x40
#define OP_EMIT_SKIP       0x41
#define OP_EMIT_ERROR      0x42
#define OP_MARK            0x43
/* EMIT_AND_JUMP: arg encoding = (token_id << 14) | jump_target (10+14 bits) */
#define OP_EMIT_AND_JUMP   0x44
#define OP_KEYWORD_LOOKUP  0x45
#define OP_LITERAL_TRIE_RUN 0x46
#define OP_SET_MATCH_ORDER  0x47
#define OP_SET_MATCH_IP     0x48
#define OP_CLEAR_BEST       0x49
#define OP_UPDATE_BEST      0x4A
#define OP_RESET_POS        0x4B
#define OP_COMMIT_BEST      0x4C
/* SET_MATCH: arg encoding = (order << 14) | action_ip (10+14 bits) */
#define OP_SET_MATCH        0x4D  /* Combined SET_MATCH_ORDER + SET_MATCH_IP */
/* LITERAL_TRIE_COMMIT: arg encoding = (const_id << 14) | fail_target (10+14 bits) */
#define OP_LITERAL_TRIE_COMMIT 0x4E  /* Combined CLEAR_BEST + LITERAL_TRIE_RUN + COMMIT_BEST */
/* EMIT_SKIP_AND_JUMP: arg = jump_target (24 bits) */
#define OP_EMIT_SKIP_AND_JUMP 0x4F  /* Combined EMIT_SKIP + JUMP */

/* Special (outside handler table range for backward compatibility) */
#define OP_HALT            0xFF

/* DFA special values */
#define DFA_DEAD_STATE      0
#define DFA_NO_ACCEPT       0xFFFF  /* Token ID indicating non-accepting state */

/* Maximum mode stack depth */
#define MAX_MODE_STACK   64

/* Maximum steps per token (prevents infinite loops) */
#define MAX_STEPS_PER_TOKEN  10000

/* VM return codes */
#define VM_CONTINUE  0
#define VM_EMIT      1
#define VM_HALT     -1

/* Forward declarations for handler types */
struct lkt_vm;
struct lkt_compiled;

/* Emit result structure (filled by emit handlers) */
typedef struct {
    uint16_t token_id;
    size_t start;
    size_t length;
} lkt_emit_result_t;

/* Unified opcode handler function type */
typedef int (*lkt_opcode_handler_t)(
    struct lkt_vm *vm,
    struct lkt_compiled *prog,
    uint32_t arg,
    lkt_emit_result_t *emit_out  /* NULL for non-emit opcodes */
);

/* Instruction: 4 bytes packed */
typedef struct {
    uint8_t opcode;
    uint8_t arg_hi;
    uint8_t arg_mid;
    uint8_t arg_lo;
} lkt_instruction_t;

#define INSTR_ARG(instr) (((uint32_t)(instr)->arg_hi << 16) | ((uint32_t)(instr)->arg_mid << 8) | (instr)->arg_lo)

/* DFA table */
typedef struct {
    uint16_t state_count;
    uint16_t class_count;
    uint8_t *byte_class;    /* 256 bytes */
    uint16_t *transitions;  /* state_count * class_count */
    uint16_t *accept_tokens; /* state_count entries, 0xFFFF = not accepting */
} lkt_dfa_table_t;

/* Jump table - dense 256-entry lookup for O(1) access */
typedef struct {
    uint32_t lookup[256];   /* Direct byte → offset mapping */
    uint32_t default_offset; /* Offset for EOF case */
} lkt_jump_table_t;

/* Constant pool */
typedef struct {
    uint16_t count;
    uint8_t **entries;      /* Array of byte pointers */
    uint16_t *lengths;      /* Array of lengths */
} lkt_constant_pool_t;

/* Keyword table entry */
typedef struct {
    uint8_t *keyword;       /* Keyword string */
    uint16_t keyword_len;   /* Keyword length */
    uint16_t token_id;      /* Token ID to emit */
} lkt_keyword_entry_t;

/* Keyword table */
typedef struct {
    uint16_t base_token_id; /* Token ID when no keyword matches */
    uint16_t entry_count;   /* Number of keyword entries */
    lkt_keyword_entry_t *entries;
} lkt_keyword_table_t;

/* Mode entry - only offset needed at runtime */
typedef struct {
    uint32_t start_offset;
} lkt_mode_t;

/* Compiled program */
typedef struct lkt_compiled {
    uint32_t instr_count;
    lkt_instruction_t *instructions;

    uint16_t dfa_count;
    lkt_dfa_table_t *dfa_tables;

    uint16_t jump_count;
    lkt_jump_table_t *jump_tables;

    uint16_t keyword_count;
    lkt_keyword_table_t *keyword_tables;

    lkt_constant_pool_t constant_pool;

    uint16_t mode_count;
    lkt_mode_t *modes;

    uint32_t default_mode_offset; /* Cached offset for :default mode */
} lkt_compiled_t;

/* VM execution state */
typedef struct lkt_vm {
    lkt_compiled_t *prog;
    const uint8_t *bytes;
    size_t len;
    size_t pos;
    size_t mark;
    size_t last_match_len;
    uint16_t last_match_order;
    uint32_t last_match_ip;
    size_t best_match_len;
    uint16_t best_match_order;
    uint32_t best_match_ip;
    uint32_t ip;        /* instruction pointer */
    uint16_t mode;
    uint16_t mode_stack[MAX_MODE_STACK];
    uint8_t mode_sp;
    int failed;         /* last match failed */
    uint16_t pending_token_id; /* keyword lookup result */
    int has_pending_token;     /* whether pending_token_id is valid */
    /* Zero-progress detection for infinite loop prevention */
    size_t last_emit_pos;      /* position at last emit */
    uint16_t zero_progress_count; /* consecutive emits without position advance */
} lkt_vm_t;

/* Maximum consecutive zero-length tokens before halting */
#define MAX_ZERO_PROGRESS_TOKENS 100

/* Function declarations */
void Init_lexer_kit_ext(void);
void lkt_vm_init(lkt_vm_t *vm, lkt_compiled_t *prog, const uint8_t *bytes, size_t len);
int lkt_vm_step(lkt_vm_t *vm, uint16_t *tok, size_t *start, size_t *length);

/**
 * Lex input and collect all tokens into a C array.
 * This avoids Ruby boundary crossings for each token.
 *
 * @param prog     Compiled lexer program
 * @param bytes    Input bytes
 * @param len      Input length
 * @param out_data Output: pointer to allocated token array [tok0, start0, len0, ...]
 * @param out_count Output: number of tokens
 * @return 0 on success, -1 on error
 *
 * Caller is responsible for freeing *out_data with xfree().
 */
int lkt_lex_collect(
    lkt_compiled_t *prog,
    const uint8_t *bytes,
    size_t len,
    int32_t **out_data,
    size_t *out_count
);

/* Ruby type data */
extern const rb_data_type_t lkt_compiled_type;

/*
 * Standalone VM helper functions (for LexerKit::VM module)
 * These are wrappers around internal functions for testing.
 */

/* Run DFA on input, returns match length or -1 if no match.
 * Returns 0 for zero-length matches (e.g., a* matching empty string). */
ssize_t lkt_standalone_dfa_run(
    uint16_t state_count,
    uint16_t class_count,
    const uint8_t *byte_class,
    const uint16_t *transitions,
    const uint16_t *accept_tokens,
    const uint8_t *input,
    size_t input_len
);

/* Run literal trie on input */
int lkt_standalone_trie_run(
    const uint8_t *trie_data,
    size_t trie_len,
    const uint8_t *input,
    size_t input_len,
    size_t *match_len,
    uint16_t *match_order,
    uint32_t *match_ip
);

/* Scan until delimiter */
size_t lkt_standalone_scan_until(
    const uint8_t *input,
    size_t input_len,
    const uint8_t *delim,
    size_t delim_len
);

/* Scan until delimiter with escape */
int lkt_standalone_scan_until_escape(
    const uint8_t *input,
    size_t input_len,
    const uint8_t *close,
    size_t close_len,
    const uint8_t *escape,
    size_t escape_len,
    size_t *result_pos
);

/*
 * Opcode handler table (table-driven dispatch)
 *
 * Each handler has the unified signature:
 *   int handler(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg, lkt_emit_result_t *emit_out)
 *
 * The table allows both:
 * - Main VM loop dispatch (via function pointers)
 * - Direct opcode testing (via lkt_execute_opcode)
 */

/* Number of opcodes (0x00 - 0x7F) */
#define OP_COUNT 128

/* Opcode handler table - defined in lexer_kit_vm.c */
extern const lkt_opcode_handler_t lkt_opcode_handlers[OP_COUNT];

/*
 * Execute a single opcode (for testing)
 *
 * @param vm       VM state
 * @param prog     Compiled program (can be NULL for some opcodes)
 * @param opcode   Opcode to execute
 * @param arg      Opcode argument
 * @param emit_out Output for emit operations (can be NULL)
 * @return VM_CONTINUE, VM_EMIT, or VM_HALT
 */
int lkt_execute_opcode(
    lkt_vm_t *vm,
    lkt_compiled_t *prog,
    uint8_t opcode,
    uint32_t arg,
    lkt_emit_result_t *emit_out
);

#endif /* LEXER_KIT_EXT_H */
