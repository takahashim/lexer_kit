//! Opcode definitions and handlers
//!
//! This module defines all opcodes and their execution handlers.
//! The opcode values must match lib/lexer_kit/ir/opcode.rb.

use crate::dfa::{match_literal, scan_until, scan_until_escape};
use crate::trie;
use crate::types::{
    CompiledProgram, EmitResult, VmResult, VmState, MAX_MODE_STACK, MAX_ZERO_PROGRESS_TOKENS,
};

// =============================================================================
// Opcode Definitions
// =============================================================================

/// DFA operations
pub const OP_DFA_RUN: u8 = 0x01;
pub const OP_DFA_RUN_IF_MATCH: u8 = 0x02;

/// Delimiter/literal operations
pub const OP_SCAN_UNTIL: u8 = 0x10;
pub const OP_MATCH_LITERAL: u8 = 0x12;
pub const OP_SCAN_UNTIL_ESCAPE: u8 = 0x13;
pub const OP_MATCH_RANGE: u8 = 0x14;
pub const OP_MATCH_LITERAL_OR_JUMP: u8 = 0x16;
pub const OP_SCAN_UNTIL_MATCH: u8 = 0x17;
pub const OP_SCAN_UNTIL_UNCLOSED: u8 = 0x18;

/// Branch/control operations
pub const OP_SWITCH_BYTE: u8 = 0x20;
pub const OP_JUMP: u8 = 0x21;
pub const OP_JUMP_IF_EOF: u8 = 0x24;

/// Mode operations
pub const OP_PUSH_MODE: u8 = 0x30;
pub const OP_POP_MODE: u8 = 0x31;

/// Token operations
pub const OP_EMIT: u8 = 0x40;
pub const OP_EMIT_SKIP: u8 = 0x41;
pub const OP_EMIT_ERROR: u8 = 0x42;
pub const OP_MARK: u8 = 0x43;
pub const OP_EMIT_AND_JUMP: u8 = 0x44;
pub const OP_KEYWORD_LOOKUP: u8 = 0x45;
pub const OP_LITERAL_TRIE_RUN: u8 = 0x46;
pub const OP_CLEAR_BEST: u8 = 0x49;
pub const OP_COMMIT_BEST: u8 = 0x4C;
pub const OP_SET_MATCH: u8 = 0x4D;
pub const OP_LITERAL_TRIE_COMMIT: u8 = 0x4E;
pub const OP_EMIT_SKIP_AND_JUMP: u8 = 0x4F;

/// Special
pub const OP_HALT: u8 = 0xFF;

// =============================================================================
// Helper Types
// =============================================================================

/// Packed argument with two fields: upper 10 bits and lower 14 bits
///
/// Used by opcodes that encode two values in a single 24-bit argument:
/// - DFA_RUN_IF_MATCH: dfa_id (10) + fail_target (14)
/// - MATCH_LITERAL_OR_JUMP: const_id (10) + fail_target (14)
/// - EMIT_AND_JUMP: token_id (10) + jump_target (14)
/// - SET_MATCH: order (10) + action_ip (14)
/// - LITERAL_TRIE_COMMIT: const_id (10) + fail_target (14)
#[derive(Debug, Clone, Copy)]
pub struct PackedArg {
    /// Upper 10 bits (bits 23:14)
    pub upper: u16,
    /// Lower 14 bits (bits 13:0)
    pub lower: u32,
}

impl PackedArg {
    /// Extract packed argument from a 24-bit value
    #[inline]
    pub fn from_u32(val: u32) -> Self {
        Self {
            upper: ((val >> 14) & 0x3FF) as u16,
            lower: val & 0x3FFF,
        }
    }
}

// =============================================================================
// Helper Functions
// =============================================================================

/// Validate jump target
#[inline]
fn validate_jump(target: u32, prog: &CompiledProgram) -> VmResult {
    if (target as usize) < prog.instructions.len() {
        VmResult::Continue
    } else {
        VmResult::Halt
    }
}

/// Load constant from pool, setting failure state if not found
///
/// Returns Some(data) if constant exists, None if not found (and sets vm.failed)
#[inline]
fn load_constant_or_fail<'a>(vm: &mut VmState<'a>, const_id: usize) -> Option<&'a [u8]> {
    match vm.prog.constant_pool.get(const_id) {
        Some(data) => Some(data),
        None => {
            vm.failed = true;
            vm.ip += 1;
            None
        }
    }
}

/// Check for zero-progress after emit (infinite loop detection)
///
/// 形式仕様: formal/tla/Progress.tla (termination via zero-progress detection).
/// Kani では扱えない多ステップ停止性のため TLA+ のみが担保する。この関数の
/// カウンタ・停止ロジックを変える場合は Progress.tla を必ず見直すこと。
#[inline]
fn check_zero_progress(vm: &mut VmState) -> VmResult {
    if vm.pos == vm.last_emit_pos {
        vm.zero_progress_count += 1;
        if vm.zero_progress_count >= MAX_ZERO_PROGRESS_TOKENS {
            vm.error = Some("no progress: too many tokens ended at the same position");
            return VmResult::Halt;
        }
    } else {
        vm.zero_progress_count = 0;
        vm.last_emit_pos = vm.pos;
    }
    VmResult::Continue
}

/// Read u16 from bytes (big-endian)
#[inline]
fn read_u16(bytes: &[u8]) -> u16 {
    ((bytes[0] as u16) << 8) | (bytes[1] as u16)
}

// =============================================================================
// Opcode Handlers
// =============================================================================

/// Execute a single opcode
///
/// Returns (VmResult, Option<EmitResult>)
pub fn execute(vm: &mut VmState, opcode: u8, arg: u32) -> (VmResult, Option<EmitResult>) {
    match opcode {
        OP_HALT => (VmResult::Halt, None),

        // DFA operations
        OP_DFA_RUN => {
            op_dfa_run(vm, arg);
            (VmResult::Continue, None)
        }
        OP_DFA_RUN_IF_MATCH => (op_dfa_run_if_match(vm, arg), None),

        // Delimiter/literal operations
        OP_SCAN_UNTIL => {
            op_scan_until(vm, arg);
            (VmResult::Continue, None)
        }
        OP_MATCH_LITERAL => {
            op_match_literal(vm, arg);
            (VmResult::Continue, None)
        }
        OP_SCAN_UNTIL_ESCAPE => {
            op_scan_until_escape(vm, arg);
            (VmResult::Continue, None)
        }
        OP_MATCH_RANGE => {
            op_match_range(vm, arg);
            (VmResult::Continue, None)
        }
        OP_MATCH_LITERAL_OR_JUMP => (op_match_literal_or_jump(vm, arg), None),
        OP_SCAN_UNTIL_MATCH => {
            op_scan_until_match(vm, arg);
            (VmResult::Continue, None)
        }
        OP_SCAN_UNTIL_UNCLOSED => {
            op_scan_until_unclosed(vm, arg);
            (VmResult::Continue, None)
        }

        // Branch/control operations
        OP_SWITCH_BYTE => (op_switch_byte(vm, arg), None),
        OP_JUMP => (op_jump(vm, arg), None),
        OP_JUMP_IF_EOF => (op_jump_if_eof(vm, arg), None),

        // Mode operations
        OP_PUSH_MODE => (op_push_mode(vm, arg), None),
        OP_POP_MODE => (op_pop_mode(vm), None),

        // Token operations
        OP_EMIT | OP_EMIT_ERROR => op_emit(vm, arg),
        OP_EMIT_SKIP => {
            let result = op_emit_skip(vm);
            (result, None)
        }
        OP_MARK => {
            op_mark(vm);
            (VmResult::Continue, None)
        }
        OP_EMIT_AND_JUMP => op_emit_and_jump(vm, arg),
        OP_KEYWORD_LOOKUP => (op_keyword_lookup(vm, arg), None),
        OP_LITERAL_TRIE_RUN => {
            op_literal_trie_run(vm, arg);
            (VmResult::Continue, None)
        }
        OP_CLEAR_BEST => {
            op_clear_best(vm);
            (VmResult::Continue, None)
        }
        OP_COMMIT_BEST => (op_commit_best(vm, arg), None),
        OP_SET_MATCH => {
            op_set_match(vm, arg);
            (VmResult::Continue, None)
        }
        OP_LITERAL_TRIE_COMMIT => (op_literal_trie_commit(vm, arg), None),
        OP_EMIT_SKIP_AND_JUMP => (op_emit_skip_and_jump(vm, arg), None),

        // Unknown opcode
        _ => (VmResult::Halt, None),
    }
}

// =============================================================================
// Individual Opcode Implementations
// =============================================================================

/// OP_MARK: Set mark position
fn op_mark(vm: &mut VmState) {
    vm.mark = vm.pos;
    vm.has_pending_token = false;
    vm.ip += 1;
}

/// OP_DFA_RUN: Execute DFA and advance position
fn op_dfa_run(vm: &mut VmState, arg: u32) {
    let dfa_id = arg as usize;
    if dfa_id >= vm.prog.dfa_tables.len() {
        vm.failed = true;
        vm.last_match_len = 0;
        vm.ip += 1;
        return;
    }

    let dfa = &vm.prog.dfa_tables[dfa_id];
    if let Some(m) = dfa.run(vm.remaining_bytes()) {
        vm.pos += m.length;
        vm.failed = false;
        vm.last_match_len = m.length;
    } else {
        vm.failed = true;
        vm.last_match_len = 0;
    }
    vm.ip += 1;
}

/// OP_DFA_RUN_IF_MATCH: Run DFA with integrated failure jump
///
/// Argument encoding:
///   - arg[23:14] = dfa_id (10 bits)
///   - arg[13:0]  = fail_target (14 bits)
fn op_dfa_run_if_match(vm: &mut VmState, arg: u32) -> VmResult {
    let packed = PackedArg::from_u32(arg);
    let dfa_id = packed.upper as usize;
    let fail_target = packed.lower;

    if dfa_id >= vm.prog.dfa_tables.len() {
        vm.failed = true;
        vm.last_match_len = 0;
        vm.ip = fail_target;
        return validate_jump(fail_target, vm.prog);
    }

    // A match of length 0 is no match (docs/semantics.ja.md 4.1).
    let dfa = &vm.prog.dfa_tables[dfa_id];
    if let Some(m) = dfa.run(vm.remaining_bytes()).filter(|m| m.length > 0) {
        vm.pos += m.length;
        vm.failed = false;
        vm.last_match_len = m.length;
        vm.ip += 1;
        VmResult::Continue
    } else {
        vm.failed = true;
        vm.last_match_len = 0;
        vm.ip = fail_target;
        validate_jump(fail_target, vm.prog)
    }
}

/// OP_SCAN_UNTIL: Scan until delimiter found
fn op_scan_until(vm: &mut VmState, arg: u32) {
    let Some(delim) = load_constant_or_fail(vm, arg as usize) else {
        return;
    };

    let remaining = vm.remaining_bytes();
    let scanned = scan_until(remaining, delim);
    vm.pos += scanned;
    vm.failed = scanned >= remaining.len();
    vm.ip += 1;
}

/// OP_SCAN_UNTIL_ESCAPE: Scan until delimiter found, skipping escape sequences
fn op_scan_until_escape(vm: &mut VmState, arg: u32) {
    let Some(config) = load_constant_or_fail(vm, arg as usize) else {
        return;
    };
    if config.len() < 4 {
        vm.failed = true;
        vm.ip += 1;
        return;
    }

    let close_len = read_u16(&config[0..2]) as usize;
    let escape_len = read_u16(&config[2..4]) as usize;

    if 4 + close_len + escape_len > config.len() {
        vm.failed = true;
        vm.ip += 1;
        return;
    }

    let close = &config[4..4 + close_len];
    let escape = &config[4 + close_len..4 + close_len + escape_len];

    let (found, end_pos) = scan_until_escape(vm.remaining_bytes(), close, escape);

    if found {
        vm.pos += end_pos;
        vm.failed = false;
    } else {
        vm.pos = vm.bytes.len();
        vm.failed = true;
    }
    vm.ip += 1;
}

/// The open, close and escape of a scan_until config:
/// [u16 open_len] [u16 close_len] [u16 escape_len] [open] [close] [escape].
fn scan_config(config: &[u8]) -> Option<(&[u8], &[u8], &[u8])> {
    if config.len() < 6 {
        return None;
    }
    let open_len = read_u16(&config[0..2]) as usize;
    let close_len = read_u16(&config[2..4]) as usize;
    let escape_len = read_u16(&config[4..6]) as usize;
    if open_len == 0 || close_len == 0 || 6 + open_len + close_len + escape_len != config.len() {
        return None;
    }
    let (open, rest) = config[6..].split_at(open_len);
    let (close, escape) = rest.split_at(close_len);
    Some((open, close, escape))
}

/// The end of a scan_until token that starts at the beginning of `bytes`, relative to it, and
/// whether its close was found (docs/semantics.ja.md 4.1, 4.4). None if the open does not match.
fn scan_until_end(bytes: &[u8], open: &[u8], close: &[u8], escape: &[u8]) -> Option<(usize, bool)> {
    if !match_literal(bytes, open) {
        return None;
    }
    let body = &bytes[open.len()..];
    let (found, hit) = if escape.is_empty() {
        let hit = scan_until(body, close);
        (hit < body.len(), hit)
    } else {
        scan_until_escape(body, close, escape)
    };
    if found {
        Some((open.len() + hit + close.len(), true))
    } else {
        Some((bytes.len(), false))
    }
}

/// OP_SCAN_UNTIL_MATCH: Match a scan_until token, from its open through its close or the end
/// of the input, as a candidate like DFA_RUN. arg = const_id of the scan_until config.
fn op_scan_until_match(vm: &mut VmState, arg: u32) {
    let Some(config) = load_constant_or_fail(vm, arg as usize) else {
        vm.last_match_len = 0;
        return;
    };
    let end = scan_config(config).and_then(|(open, close, escape)| {
        scan_until_end(vm.remaining_bytes(), open, close, escape)
    });
    match end {
        Some((length, _)) => {
            vm.pos += length;
            vm.failed = false;
            vm.last_match_len = length;
        }
        None => {
            vm.failed = true;
            vm.last_match_len = 0;
        }
    }
    vm.ip += 1;
}

/// OP_SCAN_UNTIL_UNCLOSED: After a scan_until token is chosen, record its token ID if the input
/// ended before its close. Only a token that reaches the end of the input can be unclosed.
///
/// Argument encoding:
///   - arg[23:14] = token_id (10 bits)
///   - arg[13:0]  = const_id of the scan_until config (14 bits)
fn op_scan_until_unclosed(vm: &mut VmState, arg: u32) {
    let packed = PackedArg::from_u32(arg);
    if vm.pos == vm.bytes.len() && vm.mark <= vm.bytes.len() {
        let token = vm
            .prog
            .constant_pool
            .get(packed.lower as usize)
            .and_then(scan_config)
            .and_then(|(open, close, escape)| {
                scan_until_end(&vm.bytes[vm.mark..], open, close, escape)
            });
        if let Some((_, false)) = token {
            vm.unclosed = Some(packed.upper);
        }
    }
    vm.ip += 1;
}

/// OP_MATCH_LITERAL: Match literal string
fn op_match_literal(vm: &mut VmState, arg: u32) {
    let Some(lit) = load_constant_or_fail(vm, arg as usize) else {
        vm.last_match_len = 0;
        return;
    };

    if match_literal(vm.remaining_bytes(), lit) {
        vm.pos += lit.len();
        vm.failed = false;
        vm.last_match_len = lit.len();
    } else {
        vm.failed = true;
        vm.last_match_len = 0;
    }
    vm.ip += 1;
}

/// OP_MATCH_LITERAL_OR_JUMP: Match literal with integrated failure jump
///
/// Argument encoding:
///   - arg[23:14] = const_id (10 bits)
///   - arg[13:0]  = fail_target (14 bits)
fn op_match_literal_or_jump(vm: &mut VmState, arg: u32) -> VmResult {
    let packed = PackedArg::from_u32(arg);
    let const_id = packed.upper as usize;
    let fail_target = packed.lower;

    let lit = match vm.prog.constant_pool.get(const_id) {
        Some(l) => l,
        None => {
            vm.failed = true;
            vm.last_match_len = 0;
            vm.ip = fail_target;
            return validate_jump(fail_target, vm.prog);
        }
    };

    if match_literal(vm.remaining_bytes(), lit) {
        vm.pos += lit.len();
        vm.failed = false;
        vm.last_match_len = lit.len();
        vm.ip += 1;
        VmResult::Continue
    } else {
        vm.failed = true;
        vm.last_match_len = 0;
        vm.ip = fail_target;
        validate_jump(fail_target, vm.prog)
    }
}

/// OP_MATCH_RANGE: Match byte in range [lo, hi]
fn op_match_range(vm: &mut VmState, arg: u32) {
    let lo = ((arg >> 8) & 0xFF) as u8;
    let hi = (arg & 0xFF) as u8;

    if lo > hi {
        vm.failed = true;
        vm.last_match_len = 0;
    } else if let Some(byte) = vm.current_byte() {
        if byte >= lo && byte <= hi {
            vm.pos += 1;
            vm.failed = false;
            vm.last_match_len = 1;
        } else {
            vm.failed = true;
            vm.last_match_len = 0;
        }
    } else {
        vm.failed = true;
        vm.last_match_len = 0;
    }
    vm.ip += 1;
}

/// OP_SWITCH_BYTE: Jump based on current byte
fn op_switch_byte(vm: &mut VmState, arg: u32) -> VmResult {
    let jt_id = arg as usize;
    if jt_id >= vm.prog.jump_tables.len() {
        // Falling through would run the handler of whatever follows, for any byte.
        vm.error = Some("invalid program: jump table out of range");
        return VmResult::Halt;
    }

    let jt = &vm.prog.jump_tables[jt_id];
    let target = if let Some(byte) = vm.current_byte() {
        jt.lookup[byte as usize]
    } else {
        jt.default_offset
    };

    if validate_jump(target, vm.prog) == VmResult::Halt {
        return VmResult::Halt;
    }
    vm.ip = target;
    VmResult::Continue
}

/// OP_JUMP: Unconditional jump
fn op_jump(vm: &mut VmState, arg: u32) -> VmResult {
    if validate_jump(arg, vm.prog) == VmResult::Halt {
        return VmResult::Halt;
    }
    vm.ip = arg;
    VmResult::Continue
}

/// OP_JUMP_IF_EOF: Jump if at end of input
fn op_jump_if_eof(vm: &mut VmState, arg: u32) -> VmResult {
    if vm.is_eof() {
        if validate_jump(arg, vm.prog) == VmResult::Halt {
            return VmResult::Halt;
        }
        vm.ip = arg;
    } else {
        vm.ip += 1;
    }
    VmResult::Continue
}

/// OP_PUSH_MODE: Push current mode and switch to new mode
fn op_push_mode(vm: &mut VmState, arg: u32) -> VmResult {
    if vm.mode_sp as usize >= MAX_MODE_STACK {
        vm.error = Some("mode stack overflow: exceeded maximum depth of 64");
        return VmResult::Halt;
    }
    vm.mode_stack[vm.mode_sp as usize] = vm.mode;
    vm.mode_sp += 1;
    vm.mode = arg as u16;

    let offset = vm.prog.find_mode_offset(arg as u16);
    if validate_jump(offset, vm.prog) == VmResult::Halt {
        return VmResult::Halt;
    }
    vm.ip = offset;
    VmResult::Continue
}

/// OP_POP_MODE: Pop mode from stack and return to it
fn op_pop_mode(vm: &mut VmState) -> VmResult {
    if vm.mode_sp > 0 {
        vm.mode_sp -= 1;
        vm.mode = vm.mode_stack[vm.mode_sp as usize];
    }

    let offset = vm.prog.find_mode_offset(vm.mode);
    if validate_jump(offset, vm.prog) == VmResult::Halt {
        return VmResult::Halt;
    }
    vm.ip = offset;
    VmResult::Continue
}

/// OP_EMIT: Emit token
fn op_emit(vm: &mut VmState, arg: u32) -> (VmResult, Option<EmitResult>) {
    let token_id = if vm.has_pending_token {
        let id = vm.pending_token_id;
        vm.has_pending_token = false;
        id
    } else {
        arg as u16
    };

    let start = vm.mark;
    let length = vm.pos.saturating_sub(vm.mark);
    vm.mark = vm.pos;
    vm.ip += 1;

    if check_zero_progress(vm) == VmResult::Halt {
        return (VmResult::Halt, None);
    }

    (
        VmResult::Emit,
        Some(EmitResult {
            token_id,
            start,
            length,
        }),
    )
}

/// OP_EMIT_SKIP: Skip matched content without emitting
fn op_emit_skip(vm: &mut VmState) -> VmResult {
    vm.mark = vm.pos;
    // A keyword lookup made for the skipped token must not rename the next one.
    vm.has_pending_token = false;
    vm.ip += 1;
    check_zero_progress(vm)
}

/// OP_EMIT_AND_JUMP: Emit token and jump
///
/// Argument encoding:
///   - arg[23:14] = token_id (10 bits)
///   - arg[13:0]  = jump_target (14 bits)
fn op_emit_and_jump(vm: &mut VmState, arg: u32) -> (VmResult, Option<EmitResult>) {
    let packed = PackedArg::from_u32(arg);
    let token_id_arg = packed.upper;
    let target = packed.lower;

    let token_id = if vm.has_pending_token {
        let id = vm.pending_token_id;
        vm.has_pending_token = false;
        id
    } else {
        token_id_arg
    };

    let start = vm.mark;
    let length = vm.pos.saturating_sub(vm.mark);
    vm.mark = vm.pos;

    if check_zero_progress(vm) == VmResult::Halt {
        return (VmResult::Halt, None);
    }

    if validate_jump(target, vm.prog) == VmResult::Halt {
        return (VmResult::Halt, None);
    }
    vm.ip = target;

    (
        VmResult::Emit,
        Some(EmitResult {
            token_id,
            start,
            length,
        }),
    )
}

/// OP_EMIT_SKIP_AND_JUMP: Skip content and jump
fn op_emit_skip_and_jump(vm: &mut VmState, arg: u32) -> VmResult {
    vm.mark = vm.pos;
    vm.has_pending_token = false;

    if check_zero_progress(vm) == VmResult::Halt {
        return VmResult::Halt;
    }

    if validate_jump(arg, vm.prog) == VmResult::Halt {
        return VmResult::Halt;
    }
    vm.ip = arg;
    VmResult::Continue
}

/// OP_KEYWORD_LOOKUP: Look up matched text in keyword table
fn op_keyword_lookup(vm: &mut VmState, arg: u32) -> VmResult {
    let kt_id = arg as usize;
    if kt_id >= vm.prog.keyword_tables.len() {
        // Skipping the lookup would emit keywords under the base token without an error.
        vm.error = Some("invalid program: keyword table out of range");
        return VmResult::Halt;
    }

    let kt = &vm.prog.keyword_tables[kt_id];

    // Guard against mark being beyond input bounds
    let mark = vm.mark.min(vm.bytes.len());
    let match_len = vm.pos.saturating_sub(mark);
    let match_text = &vm.bytes[mark..mark + match_len];

    vm.pending_token_id = kt.base_token_id;
    vm.has_pending_token = true;

    for entry in &kt.entries {
        if entry.keyword.len() == match_len && entry.keyword == match_text {
            vm.pending_token_id = entry.token_id;
            break;
        }
    }

    vm.ip += 1;
    VmResult::Continue
}

/// OP_LITERAL_TRIE_RUN: Run literal trie with integrated best-match update
fn op_literal_trie_run(vm: &mut VmState, arg: u32) {
    let Some(trie_data) = load_constant_or_fail(vm, arg as usize) else {
        vm.last_match_len = 0;
        vm.reset_pos_to_mark();
        return;
    };

    if let Some(m) = trie::run(trie_data, vm.remaining_bytes()) {
        vm.pos += m.length;
        vm.failed = false;
        vm.last_match_len = m.length;
        vm.last_match_order = m.order;
        vm.last_match_ip = m.action_ip;

        // Update best match if longer or same length with earlier order
        vm.update_best_if_better();
    } else {
        vm.failed = true;
        vm.last_match_len = 0;
    }

    // Reset to mark for next candidate
    vm.reset_pos_to_mark();
    vm.ip += 1;
}

/// OP_SET_MATCH: Combined regex candidate match update
///
/// Argument encoding:
///   - arg[23:14] = order (10 bits)
///   - arg[13:0]  = action_ip (14 bits)
fn op_set_match(vm: &mut VmState, arg: u32) {
    let packed = PackedArg::from_u32(arg);
    vm.last_match_order = packed.upper;
    vm.last_match_ip = packed.lower;

    // Update best match if longer or same length with earlier order
    if vm.last_match_len > 0 {
        vm.update_best_if_better();
    }

    // Reset to mark for next candidate
    vm.reset_pos_to_mark();
    vm.ip += 1;
}

/// OP_CLEAR_BEST: Reset best match tracking
fn op_clear_best(vm: &mut VmState) {
    vm.clear_best();
    vm.ip += 1;
}

/// Whether the best match ends inside the input. A malformed program can commit a stale best
/// match after `mark` has moved; `pos` must never pass the end of the input.
#[inline]
fn commit_fits(vm: &mut VmState) -> bool {
    match vm.mark.checked_add(vm.best_match_len) {
        Some(end) if end <= vm.bytes.len() => true,
        _ => {
            vm.error = Some("invalid program: a match ends past the input");
            false
        }
    }
}

/// OP_COMMIT_BEST: Jump to best match action or default
fn op_commit_best(vm: &mut VmState, arg: u32) -> VmResult {
    if vm.best_match_len > 0 {
        if !commit_fits(vm) {
            return VmResult::Halt;
        }
        vm.pos = vm.mark + vm.best_match_len;
        if validate_jump(vm.best_match_ip, vm.prog) == VmResult::Halt {
            return VmResult::Halt;
        }
        vm.ip = vm.best_match_ip;
    } else {
        if validate_jump(arg, vm.prog) == VmResult::Halt {
            return VmResult::Halt;
        }
        vm.ip = arg;
    }
    VmResult::Continue
}

/// OP_LITERAL_TRIE_COMMIT: Combined CLEAR_BEST + LITERAL_TRIE_RUN + COMMIT_BEST
///
/// Argument encoding:
///   - arg[23:14] = const_id (10 bits)
///   - arg[13:0]  = fail_target (14 bits)
fn op_literal_trie_commit(vm: &mut VmState, arg: u32) -> VmResult {
    let packed = PackedArg::from_u32(arg);
    let const_id = packed.upper as usize;
    let fail_target = packed.lower;

    // CLEAR_BEST
    vm.clear_best();

    // LITERAL_TRIE_RUN logic
    let trie_data = match vm.prog.constant_pool.get(const_id) {
        Some(t) => t,
        None => {
            if validate_jump(fail_target, vm.prog) == VmResult::Halt {
                return VmResult::Halt;
            }
            vm.ip = fail_target;
            return VmResult::Continue;
        }
    };

    if let Some(m) = trie::run(trie_data, vm.remaining_bytes()) {
        // Match found - update best_match (always better since we just cleared)
        vm.best_match_len = m.length;
        vm.best_match_order = m.order;
        vm.best_match_ip = m.action_ip;
    }

    // COMMIT_BEST
    if vm.best_match_len > 0 {
        if !commit_fits(vm) {
            return VmResult::Halt;
        }
        vm.pos = vm.mark + vm.best_match_len;
        if validate_jump(vm.best_match_ip, vm.prog) == VmResult::Halt {
            return VmResult::Halt;
        }
        vm.ip = vm.best_match_ip;
    } else {
        if validate_jump(fail_target, vm.prog) == VmResult::Halt {
            return VmResult::Halt;
        }
        vm.ip = fail_target;
    }

    VmResult::Continue
}

// Kani proof harness: verify op_switch_byte's dispatch soundness on real code.
// Mirrors formal/tla/SwitchByte.tla (DispatchSound) but checks the actual VM
// against a jump table with fully symbolic (possibly malformed) offsets.
// Run with: cargo kani
#[cfg(kani)]
mod kani_proofs {
    use super::{
        op_commit_best, op_emit, op_keyword_lookup, op_match_range, op_pop_mode, op_push_mode,
        op_switch_byte, PackedArg,
    };
    use crate::types::{
        CompiledProgram, Instruction, JumpTable, KeywordEntry, KeywordTable, VmResult, VmState,
        MAX_MODE_STACK,
    };

    // Build a CompiledProgram with `n` no-op instructions (so validate_jump has
    // a bound to check against).
    fn prog_with_instructions(n: usize) -> CompiledProgram {
        let mut prog = CompiledProgram::new();
        for _ in 0..n {
            prog.instructions.push(Instruction {
                opcode: 0,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            });
        }
        prog
    }

    /// After SWITCH_BYTE dispatch with a valid jump-table id, either the VM
    /// halts (validate_jump rejected an out-of-bounds offset) or `ip` points to
    /// a valid instruction. A malformed jump table must never leave `ip`
    /// pointing out of bounds without halting.
    #[kani::proof]
    #[kani::unwind(6)]
    fn switch_byte_dispatch_sound() {
        const N: usize = 4; // instruction count; valid ip is 0..N

        let mut prog = prog_with_instructions(N);

        // One jump table with symbolic entries: models malformed serialized
        // data whose offsets may point anywhere, including out of bounds.
        // Only entries for byte values 0 and 1 are reachable (byte is
        // constrained below), so only those need to be symbolic.
        let mut jt = JumpTable::new();
        jt.lookup[0] = kani::any();
        jt.lookup[1] = kani::any();
        jt.default_offset = kani::any();
        prog.jump_tables.push(jt);
        prog.default_mode_offset = 0;

        // Input: a single symbolic byte in {0,1}. pos selects byte-present
        // (current_byte = Some) vs EOF (current_byte = None -> default_offset).
        let byte: u8 = kani::any();
        kani::assume(byte <= 1);
        let bytes = [byte];

        let mut vm = VmState::new(&prog, &bytes);
        let pos: usize = kani::any();
        kani::assume(pos <= 1);
        vm.pos = pos;

        // arg = 0: jump-table id 0 (valid, since one table was pushed).
        let result = op_switch_byte(&mut vm, 0);

        if let VmResult::Continue = result {
            assert!((vm.ip as usize) < prog.instructions.len());
        }
    }

    /// COMMIT_BEST commits the best match correctly on the real VM:
    ///   - best_match_len > 0  => pos = mark + best_match_len, ip = best_match_ip,
    ///     if that end is inside the input; otherwise it halts with an error
    ///   - best_match_len == 0 => ip = arg (default), pos unchanged
    ///   - in both cases a Continue result leaves ip pointing at a valid
    ///     instruction (validate_jump rejects out-of-bounds action ips).
    /// Mirrors formal/tla/CommitBest.tla (CommitCorrect / NoMatchCommit /
    /// JumpValid) on the actual code, with a fully symbolic best match.
    #[kani::proof]
    #[kani::unwind(6)]
    fn commit_best_correct() {
        const N: usize = 4; // instruction count; valid ip is 0..N

        let prog = prog_with_instructions(N);
        let bytes: [u8; 4] = kani::any();
        let mut vm = VmState::new(&prog, &bytes);

        // Symbolic best match. mark and best_match_len are unconstrained, so a
        // malformed program's commit past the input (or an overflowing end) is
        // covered; best_match_ip / arg are unconstrained to model
        // arbitrary/malformed action offsets.
        let mark: usize = kani::any();
        let best_len: usize = kani::any();
        let best_ip: u32 = kani::any();
        let arg: u32 = kani::any();

        vm.mark = mark;
        vm.best_match_len = best_len;
        vm.best_match_ip = best_ip;

        let result = op_commit_best(&mut vm, arg);

        if let VmResult::Continue = result {
            // JumpValid: committed ip is always in bounds.
            assert!((vm.ip as usize) < prog.instructions.len());
            if best_len > 0 {
                // CommitCorrect: pos advanced to mark+best_len, inside the input,
                // jumped to best_ip.
                assert!(mark + best_len <= bytes.len());
                assert!(vm.pos == mark + best_len);
                assert!(vm.ip == best_ip);
            } else {
                // NoMatchCommit: jumped to the default arg.
                assert!(vm.ip == arg);
            }
        } else if best_len > 0
            && mark
                .checked_add(best_len)
                .is_none_or(|end| end > bytes.len())
        {
            // A commit past the input stops with an error.
            assert!(vm.error.is_some());
        }
    }

    /// PUSH_MODE keeps the mode stack safe (inductive step): from any valid
    /// mode_sp (0..=MAX_MODE_STACK), one push writes mode_stack in bounds and
    /// leaves mode_sp <= MAX_MODE_STACK. At depth MAX_MODE_STACK it halts
    /// (overflow guard) rather than writing out of bounds.
    /// Mirrors formal/tla/ModeStack.tla (BoundedDepth / StackConsistency).
    #[kani::proof]
    #[kani::unwind(3)]
    fn push_mode_preserves_stack_bounds() {
        let prog = prog_with_instructions(2);
        let bytes: [u8; 0] = [];
        let mut vm = VmState::new(&prog, &bytes);

        // Any valid starting depth.
        let sp: u8 = kani::any();
        kani::assume(sp as usize <= MAX_MODE_STACK);
        vm.mode_sp = sp;

        let arg: u32 = kani::any();
        let _ = op_push_mode(&mut vm, arg);

        // The mode_stack[mode_sp] write in-bounds and the mode_sp += 1 overflow
        // are checked automatically by Kani; the bound is documented here.
        assert!(vm.mode_sp as usize <= MAX_MODE_STACK);
        assert!(vm.mode_sp >= sp);
    }

    /// POP_MODE never underflows (inductive step): from any valid mode_sp, one
    /// pop reads mode_stack in bounds, does not increase the depth, and popping
    /// an empty stack (mode_sp == 0) leaves it at 0 (no u8 wrap).
    /// Mirrors formal/tla/ModeStack.tla (NoUnderflow).
    #[kani::proof]
    #[kani::unwind(3)]
    fn pop_mode_no_underflow() {
        let prog = prog_with_instructions(2);
        let bytes: [u8; 0] = [];
        let mut vm = VmState::new(&prog, &bytes);

        let sp: u8 = kani::any();
        kani::assume(sp as usize <= MAX_MODE_STACK);
        vm.mode_sp = sp;

        let _ = op_pop_mode(&mut vm);

        // No underflow / no OOB read are checked automatically by Kani.
        assert!(vm.mode_sp as usize <= MAX_MODE_STACK);
        assert!(vm.mode_sp <= sp);
    }

    /// PackedArg::from_u32 decodes a 24-bit argument into a 10-bit upper field
    /// and a 14-bit lower field. Verify the fields are always within range and
    /// losslessly reconstruct the low 24 bits (the packed encoding is a
    /// bijection on 24-bit values). Used by SET_MATCH / EMIT_AND_JUMP etc.
    #[kani::proof]
    fn packed_arg_decode_is_consistent() {
        let val: u32 = kani::any();
        let p = PackedArg::from_u32(val);

        // Field ranges: upper is 10 bits, lower is 14 bits.
        assert!(p.upper < 1024); // 2^10
        assert!(p.lower < 16384); // 2^14

        // Lossless over the low 24 bits: (upper << 14) | lower == val & 0xFFFFFF.
        assert!(((p.upper as u32) << 14) | p.lower == val & 0x00FF_FFFF);
    }

    /// op_match_range decodes [lo,hi] from arg and matches one byte. Verify it
    /// is memory-safe and consistent for a symbolic arg and symbolic input:
    /// it advances pos by at most 1, only succeeds within the input, and a
    /// success implies the current byte was in [lo,hi].
    #[kani::proof]
    #[kani::unwind(3)]
    fn match_range_is_consistent() {
        let prog = prog_with_instructions(2);

        // symbolic 0- or 1-byte input
        let byte: u8 = kani::any();
        let buf = [byte];
        let len: usize = kani::any();
        kani::assume(len <= 1);
        let input = &buf[..len];

        let mut vm = VmState::new(&prog, input);
        let start_pos = vm.pos;

        let arg: u32 = kani::any();
        op_match_range(&mut vm, arg);

        let lo = ((arg >> 8) & 0xFF) as u8;
        let hi = (arg & 0xFF) as u8;

        // pos advances by 0 or 1, never past the input.
        assert!(vm.pos == start_pos || vm.pos == start_pos + 1);
        assert!(vm.pos <= input.len());
        // last_match_len is at most one byte.
        assert!(vm.last_match_len <= 1);
        if !vm.failed {
            // success => a byte was present and in range, one byte consumed.
            assert!(vm.pos == start_pos + 1);
            assert!(start_pos < input.len());
            assert!(input[start_pos] >= lo && input[start_pos] <= hi);
        }
    }

    /// VmState::update_best_if_better keeps the best match per the maximal-munch
    /// ordering: last_match replaces best iff it is longer, or the same length
    /// with a strictly smaller definition order. Otherwise best is unchanged.
    /// Mirrors formal/tla/LongestMatch.tla on the real code.
    #[kani::proof]
    fn update_best_if_better_is_correct() {
        let prog = prog_with_instructions(1);
        let bytes: [u8; 0] = [];
        let mut vm = VmState::new(&prog, &bytes);

        // Symbolic current best and new candidate (last match).
        let ob_len: usize = kani::any();
        let ob_ord: u16 = kani::any();
        let ob_ip: u32 = kani::any();
        let lm_len: usize = kani::any();
        let lm_ord: u16 = kani::any();
        let lm_ip: u32 = kani::any();

        vm.best_match_len = ob_len;
        vm.best_match_order = ob_ord;
        vm.best_match_ip = ob_ip;
        vm.last_match_len = lm_len;
        vm.last_match_order = lm_ord;
        vm.last_match_ip = lm_ip;

        vm.update_best_if_better();

        let better = lm_len > ob_len || (lm_len == ob_len && lm_ord < ob_ord);
        if better {
            assert!(vm.best_match_len == lm_len);
            assert!(vm.best_match_order == lm_ord);
            assert!(vm.best_match_ip == lm_ip);
        } else {
            assert!(vm.best_match_len == ob_len);
            assert!(vm.best_match_order == ob_ord);
            assert!(vm.best_match_ip == ob_ip);
        }
    }

    /// op_keyword_lookup is memory-safe when pos <= bytes.len() (a VM invariant)
    /// and resolves the pending token correctly: the matched text is looked up
    /// in the keyword table, yielding the entry's token id or the base id.
    /// Uses a concrete table {"ab" -> 9, base 8}. Mirrors KeywordLookup.tla.
    #[kani::proof]
    #[kani::unwind(3)]
    fn keyword_lookup_resolves_correctly() {
        let mut prog = prog_with_instructions(2);
        let mut kt = KeywordTable::new(8); // base token id
        kt.entries.push(KeywordEntry {
            keyword: vec![0u8, 1u8], // "ab"
            token_id: 9,
        });
        prog.keyword_tables.push(kt);

        // Symbolic input over {0,1}.
        let buf: [u8; 3] = kani::any();
        kani::assume(buf[0] <= 1 && buf[1] <= 1 && buf[2] <= 1);
        let blen: usize = kani::any();
        kani::assume(blen <= 3);
        let bytes = &buf[..blen];

        let mut vm = VmState::new(&prog, bytes);
        let mark: usize = kani::any();
        let pos: usize = kani::any();
        // VM invariant at call sites: mark <= pos <= input length.
        kani::assume(mark <= pos && pos <= bytes.len());
        vm.mark = mark;
        vm.pos = pos;

        op_keyword_lookup(&mut vm, 0);

        assert!(vm.has_pending_token);
        // Resolution: token id is 9 iff the matched text is exactly "ab", else 8.
        let text = &bytes[mark..pos];
        let is_ab = text.len() == 2 && text[0] == 0 && text[1] == 1;
        if is_ab {
            assert!(vm.pending_token_id == 9);
        } else {
            assert!(vm.pending_token_id == 8);
        }
    }

    /// op_emit computes the token span correctly and advances mark: the emitted
    /// span starts at the old mark, its length is pos-mark (saturating, never
    /// underflowing), and mark moves to pos. With pos >= mark the span is
    /// contiguous up to the new mark (single-step tiling). Mirrors TokenSpans.tla.
    #[kani::proof]
    #[kani::unwind(3)]
    fn emit_span_is_correct() {
        let prog = prog_with_instructions(2);
        let bytes: [u8; 0] = [];
        let mut vm = VmState::new(&prog, &bytes);

        let mark: usize = kani::any();
        let pos: usize = kani::any();
        kani::assume(mark <= 1_000_000 && pos <= 1_000_000);
        vm.mark = mark;
        vm.pos = pos;
        vm.has_pending_token = false; // token id comes from arg
                                      // zero_progress_count is 0 (from new), so check_zero_progress cannot halt
                                      // in a single step and op_emit always yields Some.
        let arg: u32 = kani::any();

        let (_result, emit) = op_emit(&mut vm, arg);
        let e = emit.unwrap();

        assert!(e.start == mark);
        assert!(e.length == pos.saturating_sub(mark));
        assert!(vm.mark == pos); // mark advanced to pos
        if pos >= mark {
            // contiguous: span end == new mark == pos
            assert!(e.start + e.length == pos);
            assert!(e.start + e.length == vm.mark);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{scan_config, scan_until_end};

    #[test]
    fn scan_until_token_runs_through_the_close() {
        assert_eq!(
            scan_until_end(b"/* a */x", b"/*", b"*/", b""),
            Some((7, true))
        );
        assert_eq!(scan_until_end(b"\"\"", b"\"", b"\"", b""), Some((2, true)));
        assert_eq!(scan_until_end(b"x/* a */", b"/*", b"*/", b""), None);
    }

    #[test]
    fn scan_until_token_without_its_close_runs_to_the_end() {
        assert_eq!(scan_until_end(b"/* a", b"/*", b"*/", b""), Some((4, false)));
        assert_eq!(scan_until_end(b"/*", b"/*", b"*/", b""), Some((2, false)));
    }

    #[test]
    fn scan_until_skips_escapes() {
        // An escape that ends with the close
        assert_eq!(
            scan_until_end(b"\"a\\\"b\" c", b"\"", b"\"", b"\\\""),
            Some((6, true))
        );
        assert_eq!(
            scan_until_end(b"\"\\\"", b"\"", b"\"", b"\\\""),
            Some((3, false))
        );
        // An escape that starts with the close
        assert_eq!(
            scan_until_end(b"'it''s' a", b"'", b"'", b"''"),
            Some((7, true))
        );
    }

    #[test]
    fn scan_config_reads_the_three_delimiters() {
        let config = [&[0, 1, 0, 2, 0, 3][..], b"'", b"*/", b"\\*/"].concat();
        assert_eq!(
            scan_config(&config),
            Some((&b"'"[..], &b"*/"[..], &b"\\*/"[..]))
        );
    }

    #[test]
    fn scan_config_rejects_bad_configs() {
        assert_eq!(scan_config(&[0, 1, 0, 1]), None);
        assert_eq!(scan_config(&[0, 0, 0, 1, 0, 0, b'x']), None);
        assert_eq!(scan_config(&[0, 1, 0, 0, 0, 0, b'x']), None);
        assert_eq!(scan_config(&[0, 1, 0, 1, 0, 0, b'x']), None);
    }
}
