/*
 * LexerKit VM - Virtual Machine for lexer execution
 *
 * This file contains the core VM execution logic.
 */

#include "lexer_kit_ext.h"

/*
 * VM Initialization
 */

void lkt_vm_init(lkt_vm_t *vm, lkt_compiled_t *prog, const uint8_t *bytes, size_t len) {
    vm->prog = prog;
    vm->bytes = bytes;
    vm->len = len;
    vm->pos = 0;
    vm->mark = 0;
    vm->last_match_len = 0;
    vm->last_match_order = 0xFFFF;
    vm->last_match_ip = 0;
    vm->best_match_len = 0;
    vm->best_match_order = 0xFFFF;
    vm->best_match_ip = 0;
    /* Validate default_mode_offset is within instruction bounds */
    vm->ip = (prog->default_mode_offset < prog->instr_count) ? prog->default_mode_offset : 0;
    vm->mode = 0;
    vm->mode_sp = 0;
    vm->failed = 0;
    vm->pending_token_id = 0;
    vm->has_pending_token = 0;
}

/*
 * Helper Functions
 */

/* Find mode offset by index */
static uint32_t lkt_find_mode_offset(lkt_compiled_t *prog, uint16_t mode_idx) {
    uint32_t offset;
    if (mode_idx < prog->mode_count) {
        offset = prog->modes[mode_idx].start_offset;
    } else {
        offset = prog->default_mode_offset;
    }
    /* Ensure offset is within bounds */
    return (offset < prog->instr_count) ? offset : 0;
}

/* DFA execution - returns number of bytes matched, 0 on failure */
static size_t lkt_dfa_run(lkt_dfa_table_t *dfa, const uint8_t *bytes, size_t len, uint16_t *token_out) {
    uint16_t state = 1; /* Start state (0 is dead state) */
    uint16_t last_accept_token = DFA_NO_ACCEPT;
    size_t last_accept_pos = 0;

    /* Safety check: verify DFA has valid dimensions and non-NULL arrays */
    if (dfa->state_count == 0 || dfa->class_count == 0) {
        return 0;
    }
    if (!dfa->byte_class || !dfa->transitions || !dfa->accept_tokens) {
        return 0;
    }

    for (size_t i = 0; i < len && state != DFA_DEAD_STATE; i++) {
        /* Validate state is within bounds before accessing transition table */
        if (state >= dfa->state_count) {
            return 0;  /* Invalid state - return no match */
        }

        uint8_t byte = bytes[i];
        uint8_t cls = dfa->byte_class[byte];
        state = dfa->transitions[state * dfa->class_count + cls];

        if (state == DFA_DEAD_STATE || state >= dfa->state_count) break;

        /* Check if accepting state (state is bounds-checked above) */
        uint16_t token = dfa->accept_tokens[state];
        if (token != DFA_NO_ACCEPT) {
            last_accept_token = token;
            last_accept_pos = i + 1;
        }
    }

    if (last_accept_pos > 0) {
        *token_out = last_accept_token;
        return last_accept_pos;
    }

    return 0;
}

/* Scan until delimiter (using memchr for SIMD optimization) */
static size_t lkt_scan_until(const uint8_t *bytes, size_t len, const uint8_t *delim, size_t delim_len) {
    if (delim_len == 0) return len;
    if (delim_len == 1) {
        const uint8_t *found = memchr(bytes, delim[0], len);
        return found ? (size_t)(found - bytes) : len;
    }

    /* Multi-byte delimiter: search for first byte, then check rest */
    uint8_t first = delim[0];
    size_t pos = 0;

    while (pos < len) {
        const uint8_t *found = memchr(bytes + pos, first, len - pos);
        if (!found) return len;

        size_t idx = (size_t)(found - bytes);
        if (idx + delim_len > len) return len;

        if (memcmp(found, delim, delim_len) == 0) {
            return idx;
        }
        pos = idx + 1;
    }

    return len;
}

/* Match literal string */
static int lkt_match_literal(const uint8_t *bytes, size_t len, const uint8_t *literal, size_t lit_len) {
    if (len < lit_len) return 0;
    return memcmp(bytes, literal, lit_len) == 0;
}

static inline uint32_t lkt_read_u32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static inline uint16_t lkt_read_u16(const uint8_t *p) {
    return (uint16_t)((p[0] << 8) | p[1]);
}

/* Run literal trie and return best match length/order/action */
static int lkt_literal_trie_run(
    const uint8_t *trie,
    size_t trie_len,
    const uint8_t *bytes,
    size_t len,
    size_t *match_len,
    uint16_t *match_order,
    uint32_t *match_ip
) {
    if (trie_len < 8) return 0;
    uint32_t node_count = lkt_read_u32(trie);
    uint32_t edge_count = lkt_read_u32(trie + 4);
    size_t nodes_offset = 8;
    size_t nodes_size = (size_t)node_count * 12;
    size_t edges_offset = nodes_offset + nodes_size;
    size_t edges_size = (size_t)edge_count * 5;
    if (edges_offset + edges_size > trie_len) return 0;

    size_t best_len = 0;
    uint16_t best_order = 0xFFFF;
    uint32_t best_ip = 0;

    uint32_t node_idx = 0;
    size_t pos = 0;

    while (pos < len) {
        const uint8_t *node_ptr = trie + nodes_offset + node_idx * 12;
        if (node_ptr + 12 > trie + trie_len) break;
        uint32_t edge_start = lkt_read_u32(node_ptr);
        uint16_t edge_len = lkt_read_u16(node_ptr + 4);

        uint8_t byte = bytes[pos];
        uint32_t child_idx = 0xFFFFFFFF;

        size_t edge_base = edges_offset + (size_t)edge_start * 5;
        for (uint16_t i = 0; i < edge_len; i++) {
            const uint8_t *edge_ptr = trie + edge_base + (size_t)i * 5;
            if (edge_ptr + 5 > trie + trie_len) return 0;
            if (edge_ptr[0] == byte) {
                child_idx = lkt_read_u32(edge_ptr + 1);
                break;
            }
        }

        if (child_idx == 0xFFFFFFFF || child_idx >= node_count) break;

        node_idx = child_idx;
        pos++;

        const uint8_t *child_ptr = trie + nodes_offset + node_idx * 12;
        uint16_t order = lkt_read_u16(child_ptr + 6);
        uint32_t action = lkt_read_u32(child_ptr + 8);
        if (action != 0xFFFFFFFF) {
            if (pos > best_len || (pos == best_len && order < best_order)) {
                best_len = pos;
                best_order = order;
                best_ip = action;
            }
        }
    }

    if (best_len == 0) return 0;

    *match_len = best_len;
    *match_order = best_order;
    *match_ip = best_ip;
    return 1;
}

/* Scan for indented delimiter close (line-start aware, indent-aware) */
static inline void op_scan_indented_delim(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->constant_pool.count) {
        vm->failed = 1;
        vm->ip++;
        return;
    }
    const uint8_t *config = prog->constant_pool.entries[arg];
    if (!config) {
        vm->failed = 1;
        vm->ip++;
        return;
    }
    size_t config_len = prog->constant_pool.lengths[arg];
    if (config_len < 8) {
        vm->failed = 1;
        vm->ip++;
        return;
    }

    uint8_t version = config[0];
    if (version != 2) {
        /* Only version 2 is supported */
        vm->failed = 1;
        vm->ip++;
        return;
    }

    uint8_t flags = config[1];
    uint16_t open_len = (uint16_t)((config[2] << 8) | config[3]);
    uint16_t close_len = (uint16_t)((config[4] << 8) | config[5]);
    uint16_t escape_len = (uint16_t)((config[6] << 8) | config[7]);
    const uint8_t *close = config + 8;
    const uint8_t *escape = close + close_len;

    if (8 + close_len + escape_len > config_len) {
        vm->failed = 1;
        vm->ip++;
        return;
    }

    /* Flags: 0x01 = has_escape, 0x02 = indent_same_or_less */
    int has_escape = (flags & 0x01) != 0;
    int indent_same_or_less = (flags & 0x02) != 0;

    const uint8_t *bytes = vm->bytes;
    size_t len = vm->len;

    size_t open_pos = (vm->pos >= open_len) ? (vm->pos - open_len) : 0;
    size_t line_start = open_pos;
    while (line_start > 0 && bytes[line_start - 1] != '\n') {
        line_start--;
    }

    size_t open_indent = 0;
    size_t open_scan = line_start;
    while (open_scan < open_pos) {
        uint8_t c = bytes[open_scan];
        if (c == ' ') {
            open_indent++;
            open_scan++;
        } else if (c == '\t') {
            /* Tabs in indentation are not allowed */
            vm->failed = 1;
            vm->ip++;
            return;
        } else {
            break;
        }
    }

    /* Scan for close delimiter at beginning of line */
    size_t i = vm->pos;
    if (i > 0 && bytes[i - 1] != '\n') {
        while (i < len && bytes[i] != '\n') i++;
        if (i < len) i++;
    }

    while (i < len) {
        size_t indent_pos = i;
        size_t indent = 0;
        while (indent_pos < len) {
            uint8_t c = bytes[indent_pos];
            if (c == ' ') {
                indent++;
                indent_pos++;
            } else if (c == '\t') {
                /* Tabs in indentation are not allowed */
                vm->failed = 1;
                vm->ip++;
                return;
            } else {
                break;
            }
        }
        /* indent_same_or_less: close only if indent <= open_indent
           otherwise (indent: :none): any indent at BOL is OK */
        int indent_ok = 1;
        if (indent_same_or_less) {
            indent_ok = (indent <= open_indent);
        }

        if (indent_ok && close_len > 0 && indent_pos + close_len <= len &&
            memcmp(bytes + indent_pos, close, close_len) == 0) {
            /* Escape must take priority when both could match */
            if (has_escape && escape_len > 0 &&
                indent_pos + escape_len <= len &&
                memcmp(bytes + indent_pos, escape, escape_len) == 0) {
                size_t next = indent_pos + escape_len;
                while (next < len && bytes[next] != '\n') next++;
                if (next < len) {
                    i = next + 1;
                    continue;
                }
                vm->pos = len;
                vm->failed = 1;
                vm->ip++;
                return;
            }

            vm->pos = i;
            /* Store skip amount for ADVANCE_MATCH: indent + close delimiter */
            vm->last_match_len = (indent_pos - i) + close_len;
            vm->failed = 0;
            vm->ip++;
            return;
        }

        size_t next = indent_pos;
        while (next < len && bytes[next] != '\n') next++;
        if (next >= len) break;
        i = next + 1;
    }

    vm->pos = len;
    vm->failed = 1;
    vm->ip++;
}

/*
 * Jump Validation
 */

static inline int validate_jump(uint32_t target, lkt_compiled_t *prog) {
    return (target < prog->instr_count) ? VM_CONTINUE : VM_HALT;
}

/*
 * Opcode Handlers
 */

/* OP_MARK: Set mark position */
static inline void op_mark(lkt_vm_t *vm) {
    vm->mark = vm->pos;
    vm->ip++;
}

/* OP_DFA_RUN: Execute DFA and advance position */
static inline void op_dfa_run(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->dfa_count) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->ip++;
        return;
    }
    lkt_dfa_table_t *dfa = &prog->dfa_tables[arg];
    uint16_t token;
    size_t matched = lkt_dfa_run(dfa, vm->bytes + vm->pos, vm->len - vm->pos, &token);
    if (matched > 0) {
        vm->pos += matched;
        vm->failed = 0;
        vm->last_match_len = matched;
    } else {
        vm->failed = 1;
        vm->last_match_len = 0;
    }
    vm->ip++;
}

/*
 * OP_DFA_RUN_IF_MATCH: Run DFA with integrated failure jump.
 *
 * This is an optimization for single-candidate regex tokens.
 * The fail_target is embedded in the instruction argument.
 *
 * Argument encoding:
 *   - arg[23:16] = dfa_id (8bit, max 256 DFAs)
 *   - arg[15:0]  = fail_target (16bit, max 65536 instructions)
 *
 * Behavior:
 *   - On success: advance position, move to next instruction (ip++)
 *   - On failure: jump directly to fail_target
 */
static inline int op_dfa_run_if_match(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    uint16_t dfa_id = (arg >> 14) & 0x3FF;
    uint16_t fail_target = arg & 0x3FFF;

    if (dfa_id >= prog->dfa_count) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->ip = fail_target;
        return validate_jump(fail_target, prog);
    }

    lkt_dfa_table_t *dfa = &prog->dfa_tables[dfa_id];
    uint16_t token;
    size_t matched = lkt_dfa_run(dfa, vm->bytes + vm->pos, vm->len - vm->pos, &token);

    if (matched > 0) {
        vm->pos += matched;
        vm->failed = 0;
        vm->last_match_len = matched;
        vm->ip++;
        return VM_CONTINUE;
    }

    vm->failed = 1;
    vm->last_match_len = 0;
    vm->ip = fail_target;
    return validate_jump(fail_target, prog);
}

/* OP_SCAN_UNTIL: Scan until delimiter found */
static inline void op_scan_until(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->constant_pool.count) {
        vm->failed = 1;
        vm->ip++;
        return;
    }
    const uint8_t *delim = prog->constant_pool.entries[arg];
    if (!delim) {
        vm->failed = 1;
        vm->ip++;
        return;
    }
    size_t delim_len = prog->constant_pool.lengths[arg];
    size_t remaining = vm->len - vm->pos;
    size_t scanned = lkt_scan_until(vm->bytes + vm->pos, remaining, delim, delim_len);
    vm->pos += scanned;
    vm->failed = (scanned >= remaining) ? 1 : 0;
    vm->ip++;
}

/* OP_SCAN_UNTIL_ESCAPE: Scan until delimiter found, skipping escape sequences */
/* Config format: [2bytes: close_len] [2bytes: escape_len] [close bytes] [escape bytes] */
static inline void op_scan_until_escape(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->constant_pool.count) {
        vm->failed = 1;
        vm->ip++;
        return;
    }
    const uint8_t *config = prog->constant_pool.entries[arg];
    if (!config) {
        vm->failed = 1;
        vm->ip++;
        return;
    }
    size_t config_len = prog->constant_pool.lengths[arg];
    if (config_len < 4) {
        vm->failed = 1;
        vm->ip++;
        return;
    }

    uint16_t close_len = lkt_read_u16(config);
    uint16_t escape_len = lkt_read_u16(config + 2);
    if (4 + close_len + escape_len > config_len) {
        vm->failed = 1;
        vm->ip++;
        return;
    }

    const uint8_t *close = config + 4;
    const uint8_t *escape = close + close_len;

    const uint8_t *bytes = vm->bytes;
    size_t len = vm->len;
    size_t pos = vm->pos;

    while (pos < len) {
        size_t remaining = len - pos;
        size_t scanned = lkt_scan_until(bytes + pos, remaining, close, close_len);

        if (scanned >= remaining) {
            /* Delimiter not found - reached EOF */
            vm->pos = len;
            vm->failed = 1;
            vm->ip++;
            return;
        }

        size_t hit = pos + scanned;

        /* Check if escape sequence matches at this position */
        if (escape_len > 0 && hit + escape_len <= len &&
            memcmp(bytes + hit, escape, escape_len) == 0) {
            /* Escape sequence found - skip past it and continue */
            pos = hit + escape_len;
            continue;
        }

        /* Delimiter found without escape */
        vm->pos = hit;
        vm->failed = 0;
        vm->ip++;
        return;
    }

    /* Reached EOF */
    vm->pos = len;
    vm->failed = 1;
    vm->ip++;
}

/* OP_MATCH_LITERAL: Match literal string */
static inline void op_match_literal(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->constant_pool.count) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->ip++;
        return;
    }
    const uint8_t *lit = prog->constant_pool.entries[arg];
    if (!lit) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->ip++;
        return;
    }
    size_t lit_len = prog->constant_pool.lengths[arg];
    if (lkt_match_literal(vm->bytes + vm->pos, vm->len - vm->pos, lit, lit_len)) {
        vm->pos += lit_len;
        vm->failed = 0;
        vm->last_match_len = lit_len;
    } else {
        vm->failed = 1;
        vm->last_match_len = 0;
    }
    vm->ip++;
}

/* OP_ADVANCE_MATCH: Advance position by last_match_len */
static inline void op_advance_match(lkt_vm_t *vm) {
    vm->pos += vm->last_match_len;
    vm->ip++;
}

/*
 * OP_MATCH_LITERAL_OR_JUMP: Match literal with integrated failure jump.
 *
 * This is an optimization for MATCH_LITERAL + JUMP_IF_FAIL pattern.
 * The fail_target is embedded in the instruction argument.
 *
 * Argument encoding:
 *   - arg[23:16] = const_id (8bit, max 256 constants)
 *   - arg[15:0]  = fail_target (16bit, max 65536 instructions)
 *
 * Behavior:
 *   - On success: advance position, move to next instruction (ip++)
 *   - On failure: jump directly to fail_target
 */
static inline int op_match_literal_or_jump(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    uint16_t const_id = (arg >> 14) & 0x3FF;
    uint16_t fail_target = arg & 0x3FFF;

    if (const_id >= prog->constant_pool.count) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->ip = fail_target;
        return validate_jump(fail_target, prog);
    }

    const uint8_t *lit = prog->constant_pool.entries[const_id];
    if (!lit) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->ip = fail_target;
        return validate_jump(fail_target, prog);
    }

    size_t lit_len = prog->constant_pool.lengths[const_id];
    if (lkt_match_literal(vm->bytes + vm->pos, vm->len - vm->pos, lit, lit_len)) {
        vm->pos += lit_len;
        vm->failed = 0;
        vm->last_match_len = lit_len;
        vm->ip++;
        return VM_CONTINUE;
    }

    vm->failed = 1;
    vm->last_match_len = 0;
    vm->ip = fail_target;
    return validate_jump(fail_target, prog);
}

/* OP_MATCH_RANGE: Match byte in range [lo, hi] */
static inline void op_match_range(lkt_vm_t *vm, uint32_t arg) {
    uint8_t lo = (arg >> 8) & 0xFF;
    uint8_t hi = arg & 0xFF;
    if (lo > hi) {
        vm->failed = 1;
        vm->last_match_len = 0;
    } else if (vm->pos < vm->len) {
        uint8_t byte = vm->bytes[vm->pos];
        if (byte >= lo && byte <= hi) {
            vm->pos++;
            vm->failed = 0;
            vm->last_match_len = 1;
        } else {
            vm->failed = 1;
            vm->last_match_len = 0;
        }
    } else {
        vm->failed = 1;
        vm->last_match_len = 0;
    }
    vm->ip++;
}

/*
 * OP_LITERAL_TRIE_RUN: Match literal trie with integrated UPDATE_BEST + RESET_POS.
 *
 * This opcode runs the literal trie and automatically:
 * 1. Updates best_match if the result is better (longer or earlier in order)
 * 2. Resets position to mark for the next candidate
 *
 * Note: Old .lkt1 files may have explicit UPDATE_BEST + RESET_POS after this,
 * which is redundant but harmless (idempotent operations).
 */
static inline void op_literal_trie_run(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->constant_pool.count) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->pos = vm->mark;  /* RESET_POS */
        vm->ip++;
        return;
    }
    const uint8_t *trie = prog->constant_pool.entries[arg];
    if (!trie) {
        vm->failed = 1;
        vm->last_match_len = 0;
        vm->pos = vm->mark;  /* RESET_POS */
        vm->ip++;
        return;
    }
    size_t trie_len = prog->constant_pool.lengths[arg];
    size_t match_len = 0;
    uint16_t match_order = 0xFFFF;
    uint32_t match_ip = 0;

    if (lkt_literal_trie_run(trie, trie_len, vm->bytes + vm->pos, vm->len - vm->pos,
                             &match_len, &match_order, &match_ip)) {
        vm->pos += match_len;
        vm->failed = 0;
        vm->last_match_len = match_len;
        vm->last_match_order = match_order;
        vm->last_match_ip = match_ip;

        /* UPDATE_BEST: update if longer or same length with earlier order */
        if (match_len > vm->best_match_len ||
            (match_len == vm->best_match_len && match_order < vm->best_match_order)) {
            vm->best_match_len = match_len;
            vm->best_match_order = match_order;
            vm->best_match_ip = match_ip;
        }
    } else {
        vm->failed = 1;
        vm->last_match_len = 0;
    }
    /* RESET_POS: reset to mark for next candidate */
    vm->pos = vm->mark;
    vm->ip++;
}

/* OP_SET_MATCH_ORDER: Set last match order */
static inline void op_set_match_order(lkt_vm_t *vm, uint32_t arg) {
    vm->last_match_order = (uint16_t)arg;
    vm->ip++;
}

/*
 * OP_SET_MATCH_IP: Set last match action offset with integrated UPDATE_BEST + RESET_POS.
 *
 * This opcode sets last_match_ip and automatically:
 * 1. Updates best_match if the result is better (longer or earlier in order)
 * 2. Resets position to mark for the next candidate
 *
 * Note: Old .lkt1 files may have explicit UPDATE_BEST + RESET_POS after this,
 * which is redundant but harmless (idempotent operations).
 */
static inline void op_set_match_ip(lkt_vm_t *vm, uint32_t arg) {
    vm->last_match_ip = arg;

    /* UPDATE_BEST: update if longer or same length with earlier order */
    if (vm->last_match_len > 0) {
        if (vm->last_match_len > vm->best_match_len ||
            (vm->last_match_len == vm->best_match_len &&
             vm->last_match_order < vm->best_match_order)) {
            vm->best_match_len = vm->last_match_len;
            vm->best_match_order = vm->last_match_order;
            vm->best_match_ip = vm->last_match_ip;
        }
    }
    /* RESET_POS: reset to mark for next candidate */
    vm->pos = vm->mark;
    vm->ip++;
}

/*
 * OP_SET_MATCH: Combined SET_MATCH_ORDER + SET_MATCH_IP with integrated UPDATE_BEST + RESET_POS.
 *
 * Argument encoding: (order << 14) | action_ip
 * - upper 10 bits: match order (priority, 0-1023)
 * - lower 14 bits: action IP (jump target on commit, 0-16383)
 *
 * This opcode:
 * 1. Sets last_match_order from the upper 10 bits
 * 2. Sets last_match_ip from the lower 14 bits
 * 3. Updates best_match if the result is better
 * 4. Resets position to mark for the next candidate
 */
static inline void op_set_match(lkt_vm_t *vm, uint32_t arg) {
    uint16_t order = (arg >> 14) & 0x3FF;
    uint16_t ip = arg & 0x3FFF;

    vm->last_match_order = order;
    vm->last_match_ip = ip;

    /* UPDATE_BEST: update if longer or same length with earlier order */
    if (vm->last_match_len > 0) {
        if (vm->last_match_len > vm->best_match_len ||
            (vm->last_match_len == vm->best_match_len &&
             vm->last_match_order < vm->best_match_order)) {
            vm->best_match_len = vm->last_match_len;
            vm->best_match_order = vm->last_match_order;
            vm->best_match_ip = vm->last_match_ip;
        }
    }
    /* RESET_POS: reset to mark for next candidate */
    vm->pos = vm->mark;
    vm->ip++;
}

/* OP_CLEAR_BEST: Reset best match tracking */
static inline void op_clear_best(lkt_vm_t *vm) {
    vm->best_match_len = 0;
    vm->best_match_order = 0xFFFF;
    vm->best_match_ip = 0;
    vm->ip++;
}

/* OP_UPDATE_BEST: Record best match if longer or earlier in order */
static inline void op_update_best(lkt_vm_t *vm) {
    if (vm->last_match_len == 0) {
        vm->ip++;
        return;
    }
    if (vm->last_match_len > vm->best_match_len ||
        (vm->last_match_len == vm->best_match_len && vm->last_match_order < vm->best_match_order)) {
        vm->best_match_len = vm->last_match_len;
        vm->best_match_order = vm->last_match_order;
        vm->best_match_ip = vm->last_match_ip;
    }
    vm->ip++;
}

/* OP_RESET_POS: Reset position to mark */
static inline void op_reset_pos(lkt_vm_t *vm) {
    vm->pos = vm->mark;
    vm->ip++;
}

/* OP_COMMIT_BEST: Jump to best match action or default */
static inline int op_commit_best(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (vm->best_match_len > 0) {
        vm->pos = vm->mark + vm->best_match_len;
        if (validate_jump(vm->best_match_ip, prog) == VM_HALT) return VM_HALT;
        vm->ip = vm->best_match_ip;
    } else {
        if (validate_jump(arg, prog) == VM_HALT) return VM_HALT;
        vm->ip = arg;
    }
    return VM_CONTINUE;
}

/*
 * OP_LITERAL_TRIE_COMMIT: Combined CLEAR_BEST + LITERAL_TRIE_RUN + COMMIT_BEST for literal-only matching.
 *
 * Argument encoding: (const_id << 14) | fail_target
 * - upper 10 bits: constant pool ID for the literal trie (0-1023)
 * - lower 14 bits: jump target on no match (0-16383)
 *
 * This opcode:
 * 1. Clears best match state
 * 2. Runs the literal trie (which also updates best_match)
 * 3. If match found: advances position and jumps to best_match_ip
 * 4. If no match: jumps to fail_target
 */
static inline int op_literal_trie_commit(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    uint16_t const_id = (arg >> 14) & 0x3FF;
    uint16_t fail_target = arg & 0x3FFF;

    /* CLEAR_BEST */
    vm->best_match_len = 0;
    vm->best_match_order = 0xFFFF;
    vm->best_match_ip = 0;

    /* LITERAL_TRIE_RUN logic */
    if (const_id >= prog->constant_pool.count) {
        if (validate_jump(fail_target, prog) == VM_HALT) return VM_HALT;
        vm->ip = fail_target;
        return VM_CONTINUE;
    }
    const uint8_t *trie = prog->constant_pool.entries[const_id];
    if (!trie) {
        if (validate_jump(fail_target, prog) == VM_HALT) return VM_HALT;
        vm->ip = fail_target;
        return VM_CONTINUE;
    }
    size_t trie_len = prog->constant_pool.lengths[const_id];
    size_t match_len = 0;
    uint16_t match_order = 0xFFFF;
    uint32_t match_ip = 0;

    if (lkt_literal_trie_run(trie, trie_len, vm->bytes + vm->pos, vm->len - vm->pos,
                             &match_len, &match_order, &match_ip)) {
        /* Match found - update best_match (always better since we just cleared) */
        vm->best_match_len = match_len;
        vm->best_match_order = match_order;
        vm->best_match_ip = match_ip;
    }

    /* COMMIT_BEST */
    if (vm->best_match_len > 0) {
        vm->pos = vm->mark + vm->best_match_len;
        if (validate_jump(vm->best_match_ip, prog) == VM_HALT) return VM_HALT;
        vm->ip = vm->best_match_ip;
    } else {
        if (validate_jump(fail_target, prog) == VM_HALT) return VM_HALT;
        vm->ip = fail_target;
    }
    return VM_CONTINUE;
}

/* OP_SWITCH_BYTE: Jump based on current byte - O(1) lookup */
static inline int op_switch_byte(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->jump_count) {
        vm->ip++;
        return VM_CONTINUE;
    }
    lkt_jump_table_t *jt = &prog->jump_tables[arg];

    uint32_t target;
    if (vm->pos < vm->len) {
        uint8_t byte = vm->bytes[vm->pos];
        target = jt->lookup[byte];
    } else {
        /* EOF: use explicit default_offset (matches Ruby behavior) */
        target = jt->default_offset;
    }

    if (validate_jump(target, prog) == VM_HALT) return VM_HALT;
    vm->ip = target;
    return VM_CONTINUE;
}

/* OP_JUMP: Unconditional jump */
static inline int op_jump(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (validate_jump(arg, prog) == VM_HALT) return VM_HALT;
    vm->ip = arg;
    return VM_CONTINUE;
}

/* OP_JUMP_IF_EOF: Jump if at end of input */
static inline int op_jump_if_eof(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (vm->pos >= vm->len) {
        if (validate_jump(arg, prog) == VM_HALT) return VM_HALT;
        vm->ip = arg;
    } else {
        vm->ip++;
    }
    return VM_CONTINUE;
}

/* OP_JUMP_IF_FAIL: Jump if last match failed */
static inline int op_jump_if_fail(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (vm->failed) {
        if (validate_jump(arg, prog) == VM_HALT) return VM_HALT;
        vm->ip = arg;
    } else {
        vm->ip++;
    }
    return VM_CONTINUE;
}

/* OP_PUSH_MODE: Push current mode and switch to new mode */
static inline int op_push_mode(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (vm->mode_sp >= MAX_MODE_STACK) {
        rb_raise(rb_eRuntimeError, "mode stack overflow: exceeded maximum depth of %d", MAX_MODE_STACK);
    }
    vm->mode_stack[vm->mode_sp++] = vm->mode;
    vm->mode = (uint16_t)arg;
    uint32_t offset = lkt_find_mode_offset(prog, (uint16_t)arg);
    if (validate_jump(offset, prog) == VM_HALT) return VM_HALT;
    vm->ip = offset;
    return VM_CONTINUE;
}

/* OP_POP_MODE: Pop mode from stack and return to it */
static inline int op_pop_mode(lkt_vm_t *vm, lkt_compiled_t *prog) {
    if (vm->mode_sp > 0) {
        vm->mode = vm->mode_stack[--vm->mode_sp];
    }
    uint32_t offset = lkt_find_mode_offset(prog, vm->mode);
    if (validate_jump(offset, prog) == VM_HALT) return VM_HALT;
    vm->ip = offset;
    return VM_CONTINUE;
}

/* OP_EMIT / OP_EMIT_ERROR: Emit token */
static inline void op_emit(lkt_vm_t *vm, uint32_t arg, uint16_t *tok, size_t *start, size_t *length) {
    if (vm->has_pending_token) {
        *tok = vm->pending_token_id;
        vm->has_pending_token = 0;
    } else {
        *tok = (uint16_t)arg;
    }
    *start = vm->mark;
    /* Guard against underflow if mark > pos (shouldn't happen, but be safe) */
    *length = (vm->pos >= vm->mark) ? (vm->pos - vm->mark) : 0;
    vm->mark = vm->pos;
    vm->ip++;
}

/* OP_EMIT_SKIP: Skip matched content without emitting */
static inline void op_emit_skip(lkt_vm_t *vm) {
    vm->mark = vm->pos;
    vm->ip++;
}

/*
 * OP_EMIT_AND_JUMP: Emit token and jump in one instruction.
 *
 * This is an optimization for the common EMIT + JUMP pattern.
 *
 * Argument encoding: (token_id << 14) | jump_target
 *   - upper 10 bits: token_id (0-1023)
 *   - lower 14 bits: jump_target (0-16383)
 */
static inline int op_emit_and_jump(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg,
                                    uint16_t *tok, size_t *start, size_t *length) {
    uint16_t token_id = (arg >> 14) & 0x3FF;
    uint16_t target = arg & 0x3FFF;

    /* EMIT part */
    if (vm->has_pending_token) {
        *tok = vm->pending_token_id;
        vm->has_pending_token = 0;
    } else {
        *tok = token_id;
    }
    *start = vm->mark;
    *length = (vm->pos >= vm->mark) ? (vm->pos - vm->mark) : 0;
    vm->mark = vm->pos;

    /* JUMP part */
    if (validate_jump(target, prog) == VM_HALT) return VM_HALT;
    vm->ip = target;
    return VM_EMIT;
}

/*
 * OP_EMIT_SKIP_AND_JUMP: Skip content and jump in one instruction.
 *
 * This is an optimization for the common EMIT_SKIP + JUMP pattern.
 *
 * Argument: jump_target (24 bits)
 */
static inline int op_emit_skip_and_jump(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    /* EMIT_SKIP part */
    vm->mark = vm->pos;

    /* JUMP part */
    if (validate_jump(arg, prog) == VM_HALT) return VM_HALT;
    vm->ip = arg;
    return VM_CONTINUE;
}

/* OP_KEYWORD_LOOKUP: Look up matched text in keyword table */
static inline void op_keyword_lookup(lkt_vm_t *vm, lkt_compiled_t *prog, uint32_t arg) {
    if (arg >= prog->keyword_count) {
        vm->ip++;
        return;
    }
    lkt_keyword_table_t *kt = &prog->keyword_tables[arg];
    /* Guard against mark being beyond input bounds */
    if (vm->mark > vm->len) {
        vm->mark = vm->len;
    }
    /* Guard against underflow if mark > pos */
    size_t match_len = (vm->pos >= vm->mark) ? (vm->pos - vm->mark) : 0;
    const uint8_t *match_text = vm->bytes + vm->mark;

    vm->pending_token_id = kt->base_token_id;
    vm->has_pending_token = 1;
    for (uint16_t i = 0; i < kt->entry_count; i++) {
        if (kt->entries[i].keyword_len == match_len &&
            memcmp(kt->entries[i].keyword, match_text, match_len) == 0) {
            vm->pending_token_id = kt->entries[i].token_id;
            break;
        }
    }
    vm->ip++;
}

/*
 * VM Main Execution Loop
 */

int lkt_vm_step(lkt_vm_t *vm, uint16_t *tok, size_t *start, size_t *length) {
    lkt_compiled_t *prog = vm->prog;
    int step_count = 0;

    while (vm->ip < prog->instr_count) {
        lkt_instruction_t *instr = &prog->instructions[vm->ip];
        uint32_t arg = INSTR_ARG(instr);

        if (++step_count > MAX_STEPS_PER_TOKEN) return VM_HALT;

        switch (instr->opcode) {
        case OP_HALT:
            return VM_HALT;

        case OP_MARK:
            op_mark(vm);
            break;

        case OP_DFA_RUN:
            op_dfa_run(vm, prog, arg);
            break;
        case OP_DFA_RUN_IF_MATCH:
            if (op_dfa_run_if_match(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_SCAN_UNTIL:
            op_scan_until(vm, prog, arg);
            break;
        case OP_SCAN_UNTIL_ESCAPE:
            op_scan_until_escape(vm, prog, arg);
            break;
        case OP_SCAN_INDENTED_DELIM:
            op_scan_indented_delim(vm, prog, arg);
            break;

        case OP_MATCH_LITERAL:
            op_match_literal(vm, prog, arg);
            break;
        case OP_MATCH_LITERAL_OR_JUMP:
            if (op_match_literal_or_jump(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_ADVANCE_MATCH:
            op_advance_match(vm);
            break;

        case OP_MATCH_RANGE:
            op_match_range(vm, arg);
            break;

        case OP_LITERAL_TRIE_RUN:
            op_literal_trie_run(vm, prog, arg);
            break;

        case OP_SWITCH_BYTE:
            if (op_switch_byte(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_JUMP:
            if (op_jump(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_JUMP_IF_EOF:
            if (op_jump_if_eof(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_JUMP_IF_FAIL:
            if (op_jump_if_fail(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_SET_MATCH_ORDER:
            op_set_match_order(vm, arg);
            break;

        case OP_SET_MATCH_IP:
            op_set_match_ip(vm, arg);
            break;

        case OP_CLEAR_BEST:
            op_clear_best(vm);
            break;

        case OP_UPDATE_BEST:
            op_update_best(vm);
            break;

        case OP_RESET_POS:
            op_reset_pos(vm);
            break;

        case OP_COMMIT_BEST:
            if (op_commit_best(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_SET_MATCH:
            op_set_match(vm, arg);
            break;

        case OP_LITERAL_TRIE_COMMIT:
            if (op_literal_trie_commit(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_PUSH_MODE:
            if (op_push_mode(vm, prog, arg) == VM_HALT) return VM_HALT;
            break;

        case OP_POP_MODE:
            if (op_pop_mode(vm, prog) == VM_HALT) return VM_HALT;
            break;

        case OP_EMIT:
        case OP_EMIT_ERROR:
            op_emit(vm, arg, tok, start, length);
            return VM_EMIT;

        case OP_EMIT_AND_JUMP:
            return op_emit_and_jump(vm, prog, arg, tok, start, length);

        case OP_EMIT_SKIP:
            op_emit_skip(vm);
            break;

        case OP_EMIT_SKIP_AND_JUMP:
            return op_emit_skip_and_jump(vm, prog, arg);

        case OP_KEYWORD_LOOKUP:
            op_keyword_lookup(vm, prog, arg);
            break;

        default:
            return VM_HALT;
        }
    }

    return VM_HALT;
}

/*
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
#define LEX_COLLECT_STRIDE 3
#define LEX_COLLECT_INITIAL_CAPACITY 256

int lkt_lex_collect(
    lkt_compiled_t *prog,
    const uint8_t *bytes,
    size_t len,
    int32_t **out_data,
    size_t *out_count
) {
    lkt_vm_t vm;
    lkt_vm_init(&vm, prog, bytes, len);

    int32_t *data = NULL;
    size_t capacity = 0;
    size_t count = 0;

    uint16_t tok;
    size_t start, length;

    while (1) {
        int result = lkt_vm_step(&vm, &tok, &start, &length);
        if (result < 0) break;  /* EOF or error */
        if (result > 0) {
            /* Skip empty tokens unless token_id is non-zero */
            if (length > 0 || tok != 0) {
                /* Grow buffer if needed */
                if ((count + 1) * LEX_COLLECT_STRIDE > capacity) {
                    capacity = capacity == 0 ? LEX_COLLECT_INITIAL_CAPACITY : capacity * 2;
                    REALLOC_N(data, int32_t, capacity);
                }

                /* Safety: check for int32_t overflow (inputs > 2GB) */
                if (start > INT32_MAX || length > INT32_MAX) {
                    if (data) xfree(data);
                    *out_data = NULL;
                    *out_count = 0;
                    return -1;  /* Error: values too large */
                }

                size_t idx = count * LEX_COLLECT_STRIDE;
                data[idx]     = (int32_t)tok;
                data[idx + 1] = (int32_t)start;
                data[idx + 2] = (int32_t)length;
                count++;
            }
        }
    }

    *out_data = data;
    *out_count = count;
    return 0;
}

/*
 * Standalone VM helper functions (for LexerKit::VM module)
 */

size_t lkt_standalone_dfa_run(
    uint16_t state_count,
    uint16_t class_count,
    const uint8_t *byte_class,
    const uint16_t *transitions,
    const uint16_t *accept_tokens,
    const uint8_t *input,
    size_t input_len
) {
    uint16_t state = 1; /* Start state (0 is dead state) */
    uint16_t last_accept_token = DFA_NO_ACCEPT;
    size_t last_accept_pos = 0;

    if (state_count == 0 || class_count == 0) return 0;
    if (!byte_class || !transitions || !accept_tokens) return 0;

    for (size_t i = 0; i < input_len && state != DFA_DEAD_STATE; i++) {
        if (state >= state_count) return 0;

        uint8_t byte = input[i];
        uint8_t cls = byte_class[byte];
        state = transitions[state * class_count + cls];

        if (state == DFA_DEAD_STATE || state >= state_count) break;

        uint16_t token = accept_tokens[state];
        if (token != DFA_NO_ACCEPT) {
            last_accept_token = token;
            last_accept_pos = i + 1;
        }
    }

    return last_accept_pos;
}

int lkt_standalone_trie_run(
    const uint8_t *trie_data,
    size_t trie_len,
    const uint8_t *input,
    size_t input_len,
    size_t *match_len,
    uint16_t *match_order,
    uint32_t *match_ip
) {
    return lkt_literal_trie_run(trie_data, trie_len, input, input_len,
                                 match_len, match_order, match_ip);
}

size_t lkt_standalone_scan_until(
    const uint8_t *input,
    size_t input_len,
    const uint8_t *delim,
    size_t delim_len
) {
    return lkt_scan_until(input, input_len, delim, delim_len);
}

int lkt_standalone_scan_until_escape(
    const uint8_t *input,
    size_t input_len,
    const uint8_t *close,
    size_t close_len,
    const uint8_t *escape,
    size_t escape_len,
    size_t *result_pos
) {
    size_t pos = 0;

    while (pos < input_len) {
        size_t remaining = input_len - pos;
        size_t scanned = lkt_scan_until(input + pos, remaining, close, close_len);

        if (scanned >= remaining) {
            /* Delimiter not found */
            return 0;
        }

        size_t hit = pos + scanned;

        /* Check if escape matches at this position */
        if (escape_len > 0 && hit + escape_len <= input_len &&
            memcmp(input + hit, escape, escape_len) == 0) {
            /* Escape found - skip past it */
            pos = hit + escape_len;
            continue;
        }

        /* Unescaped delimiter found */
        *result_pos = hit;
        return 1;
    }

    return 0;
}
