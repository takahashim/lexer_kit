//! VM execution loop
//!
//! This module implements the main VM execution logic.

use crate::opcodes::{self, OP_HALT};
use crate::types::{CompiledProgram, EmitResult, VmResult, VmState, MAX_STEPS_PER_TOKEN};

/// Reserved token IDs (must match lib/lexer_kit.rb)
/// - 0:   Internal sentinel (never emitted)
/// - 1:   INVALID (error token)
/// - 2-7: Reserved for future use
/// - 8+:  User-defined tokens
const INVALID_TOKEN_ID: u16 = 1;
const FIRST_USER_TOKEN_ID: u16 = 8;

/// Check if a token_id is valid for emission
/// Valid tokens are: INVALID (1) for error tokens, or user tokens (>= 8)
#[inline]
fn is_valid_token_id(token_id: u16) -> bool {
    token_id == INVALID_TOKEN_ID || token_id >= FIRST_USER_TOKEN_ID
}

/// VM step result
#[derive(Debug, Clone, Copy)]
pub enum StepResult {
    /// Token was emitted
    Emit(EmitResult),
    /// Execution halted (EOF or error)
    Halt,
}

/// Execute one token step of the VM
///
/// This function executes instructions until a token is emitted or the VM halts.
/// `HALT` and running off the end of the instructions end normally; every other halt sets
/// `vm.error`.
///
/// The step budget counts instructions since input was last consumed: a skipped token
/// moves `mark` and starts a new budget, so a long run of skipped tokens is not cut short.
pub fn step(vm: &mut VmState) -> StepResult {
    let mut step_count = 0u32;

    while (vm.ip as usize) < vm.prog.instructions.len() {
        let instr = &vm.prog.instructions[vm.ip as usize];
        let arg = instr.arg();
        let opcode = instr.opcode;

        step_count += 1;
        if step_count > MAX_STEPS_PER_TOKEN {
            vm.error =
                Some("step limit exceeded: the program ran too long without consuming input");
            return StepResult::Halt;
        }

        // Handle OP_HALT specially
        if opcode == OP_HALT {
            return StepResult::Halt;
        }

        let mark = vm.mark;
        let (result, emit) = opcodes::execute(vm, opcode, arg);

        match result {
            VmResult::Emit => {
                if let Some(emit_result) = emit {
                    return StepResult::Emit(emit_result);
                }
            }
            VmResult::Halt => {
                if vm.error.is_none() {
                    vm.error = Some("invalid program: unknown opcode or jump target out of range");
                }
                return StepResult::Halt;
            }
            VmResult::Continue => {
                // Only a mark that moved forward inside the input starts a new budget: a
                // malformed program can move it past the end (COMMIT_BEST of a stale best
                // match) without reading input, and must not loop forever.
                if vm.mark > mark && vm.mark <= vm.bytes.len() {
                    step_count = 0;
                }
            }
        }
    }

    StepResult::Halt
}

/// Collect all tokens from input
///
/// This is the batch collection function that avoids Ruby boundary crossings.
/// Returns Err with error message if VM encounters a runtime error.
///
/// 形式仕様: 実行ループ全体の性質は多ステップ・統合のため Kani では扱えず、
/// TLA+ が担保する — formal/tla/Progress.tla (停止性), ModeEmit.tla (モード x EMIT),
/// EndToEnd.tla (トークン列全体)。加えて spec/formal_conformance_spec.rb が
/// EndToEnd.tla の具体例を実パイプラインで検証する。この走査ループの意味を
/// 変える場合は上記を見直すこと。
pub fn collect_tokens(
    prog: &CompiledProgram,
    bytes: &[u8],
) -> Result<Vec<(u16, usize, usize)>, &'static str> {
    lex(prog, bytes).map(|lexed| lexed.tokens)
}

/// The result of lexing a whole input (docs/semantics.ja.md 5).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Lexed {
    /// (token ID, start, length) of each token
    pub tokens: Vec<(u16, usize, usize)>,
    /// The mode IDs of the mode stack at the end, without the default mode at the bottom
    pub end_modes: Vec<u16>,
    /// The token ID of the scan_until the input ended inside, if any
    pub unclosed: Option<u16>,
}

/// Lex the whole input: the tokens, and the state at the end of the input.
pub fn lex(prog: &CompiledProgram, bytes: &[u8]) -> Result<Lexed, &'static str> {
    let mut vm = VmState::new(prog, bytes);
    let mut tokens = Vec::new();

    loop {
        match step(&mut vm) {
            StepResult::Emit(emit) => {
                // Filter tokens:
                // - Must have length > 0 (skip zero-length tokens)
                // - Must have valid token_id (INVALID=1 or user tokens >= 8)
                // This guards against malformed serialized data with reserved token IDs
                if emit.length > 0 && is_valid_token_id(emit.token_id) {
                    tokens.push((emit.token_id, emit.start, emit.length));
                }
            }
            StepResult::Halt => {
                // Check for error
                if let Some(err) = vm.error {
                    return Err(err);
                }
                break;
            }
        }
    }

    Ok(Lexed {
        tokens,
        end_modes: vm.end_modes(),
        unclosed: vm.unclosed,
    })
}

/// Token iterator for streaming tokenization
pub struct TokenIterator<'a> {
    vm: VmState<'a>,
    done: bool,
}

impl<'a> TokenIterator<'a> {
    #[allow(dead_code)] // Used in tests
    pub fn new(prog: &'a CompiledProgram, bytes: &'a [u8]) -> Self {
        Self {
            vm: VmState::new(prog, bytes),
            done: false,
        }
    }

    /// The runtime error that ended the iteration, if any. `None` after the last token means
    /// the input was lexed to its end; `Some` means the tokens so far are only a prefix.
    pub fn error(&self) -> Option<&'static str> {
        self.vm.error
    }
}

impl<'a> Iterator for TokenIterator<'a> {
    type Item = (u16, usize, usize);

    fn next(&mut self) -> Option<Self::Item> {
        if self.done {
            return None;
        }

        loop {
            match step(&mut self.vm) {
                StepResult::Emit(emit) => {
                    // Filter tokens:
                    // - Must have length > 0 (skip zero-length tokens)
                    // - Must have valid token_id (INVALID=1 or user tokens >= 8)
                    // This guards against malformed serialized data with reserved token IDs
                    if emit.length > 0 && is_valid_token_id(emit.token_id) {
                        return Some((emit.token_id, emit.start, emit.length));
                    }
                }
                StepResult::Halt => {
                    self.done = true;
                    return None;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{DfaTable, Instruction, KeywordEntry, KeywordTable, Mode};

    fn create_simple_program() -> CompiledProgram {
        // Create a simple program that matches "a" and emits token 1
        let mut prog = CompiledProgram::new();

        // DFA that matches 'a'
        let mut dfa = DfaTable::new();
        dfa.state_count = 3;
        dfa.class_count = 2;
        dfa.byte_class = vec![0; 256];
        dfa.byte_class[b'a' as usize] = 1; // 'a' is class 1
                                           // Transitions: state 0 is dead, state 1 is start, state 2 is accept
                                           // transitions[state * class_count + class]
        dfa.transitions = vec![
            0, 0, // state 0 (dead)
            0, 2, // state 1: class 0 -> dead, class 1 ('a') -> state 2
            0, 0, // state 2 (accept): all -> dead
        ];
        dfa.accept_tokens = vec![
            0xFFFF, // state 0: not accepting
            0xFFFF, // state 1: not accepting
            1,      // state 2: token 1
        ];
        prog.dfa_tables.push(dfa);

        // Instructions:
        // 0: MARK
        // 1: DFA_RUN_IF_MATCH (dfa=0, fail->4)
        // 2: EMIT 1
        // 3: JUMP 0 (loop)
        // 4: HALT
        prog.instructions = vec![
            Instruction {
                opcode: opcodes::OP_MARK,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
            Instruction {
                opcode: opcodes::OP_DFA_RUN_IF_MATCH,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 4,
            },
            Instruction {
                opcode: opcodes::OP_EMIT,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 1,
            },
            Instruction {
                opcode: opcodes::OP_JUMP,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
            Instruction {
                opcode: opcodes::OP_HALT,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
        ];

        prog.modes.push(Mode { start_offset: 0 });
        prog.default_mode_offset = 0;

        prog
    }

    #[test]
    fn test_vm_single_token() {
        let prog = create_simple_program();
        let tokens = collect_tokens(&prog, b"a").unwrap();
        assert_eq!(tokens.len(), 1);
        assert_eq!(tokens[0], (1, 0, 1));
    }

    #[test]
    fn test_vm_multiple_tokens() {
        let prog = create_simple_program();
        let tokens = collect_tokens(&prog, b"aaa").unwrap();
        assert_eq!(tokens.len(), 3);
        assert_eq!(tokens[0], (1, 0, 1));
        assert_eq!(tokens[1], (1, 1, 1));
        assert_eq!(tokens[2], (1, 2, 1));
    }

    #[test]
    fn test_vm_no_match() {
        let prog = create_simple_program();
        let tokens = collect_tokens(&prog, b"b").unwrap();
        assert_eq!(tokens.len(), 0);
    }

    fn ins(opcode: u8, arg: u32) -> Instruction {
        Instruction {
            opcode,
            arg_hi: (arg >> 16) as u8,
            arg_mid: (arg >> 8) as u8,
            arg_lo: arg as u8,
        }
    }

    /// `dfa=upper, fail=lower` for the packed opcodes.
    fn packed(upper: u32, lower: u32) -> u32 {
        (upper << 14) | lower
    }

    /// A DFA that matches one `byte`, or with `plus` a run of them.
    fn dfa_byte(byte: u8, plus: bool) -> DfaTable {
        let mut dfa = DfaTable::new();
        dfa.state_count = 3;
        dfa.class_count = 2;
        dfa.byte_class = vec![0; 256];
        dfa.byte_class[byte as usize] = 1;
        dfa.transitions = vec![0, 0, 0, 2, 0, if plus { 2 } else { 0 }];
        dfa.accept_tokens = vec![0xFFFF, 0xFFFF, 1];
        dfa
    }

    /// Skips each `a` as its own token, emits runs of `b` as token 8, and halts on anything else.
    /// With `keywords`, a keyword lookup runs before the skip, as the compiler emits it.
    fn skip_a_emit_b(keywords: bool) -> CompiledProgram {
        let mut prog = CompiledProgram::new();
        prog.dfa_tables.push(dfa_byte(b'a', false));
        prog.dfa_tables.push(dfa_byte(b'b', true));
        let mut kt = KeywordTable::new(9);
        kt.entries.push(KeywordEntry {
            keyword: b"a".to_vec(),
            token_id: 10,
        });
        prog.keyword_tables.push(kt);
        let lookup = if keywords {
            ins(opcodes::OP_KEYWORD_LOOKUP, 0)
        } else {
            ins(opcodes::OP_JUMP, 4)
        };
        prog.instructions = vec![
            ins(opcodes::OP_JUMP_IF_EOF, 8),                 // 0
            ins(opcodes::OP_MARK, 0),                        // 1
            ins(opcodes::OP_DFA_RUN_IF_MATCH, packed(0, 5)), // 2
            lookup,                                          // 3
            ins(opcodes::OP_EMIT_SKIP_AND_JUMP, 0),          // 4
            ins(opcodes::OP_DFA_RUN_IF_MATCH, packed(1, 8)), // 5
            ins(opcodes::OP_EMIT, 8),                        // 6
            ins(opcodes::OP_JUMP, 0),                        // 7
            ins(opcodes::OP_HALT, 0),                        // 8
        ];
        prog.modes.push(Mode { start_offset: 0 });
        prog
    }

    #[test]
    fn test_many_skipped_tokens_keep_the_rest_of_the_input() {
        let prog = skip_a_emit_b(false);
        let input = "a".repeat(20_000) + "bb";
        let tokens = collect_tokens(&prog, input.as_bytes()).unwrap();
        assert_eq!(tokens, vec![(8, 20_000, 2)]);
    }

    #[test]
    fn test_skipped_keyword_does_not_rename_the_next_token() {
        let prog = skip_a_emit_b(true);
        let tokens = collect_tokens(&prog, b"ab").unwrap();
        assert_eq!(tokens, vec![(8, 1, 1)]);
    }

    #[test]
    fn test_loop_without_progress_is_an_error() {
        let mut prog = CompiledProgram::new();
        prog.instructions = vec![ins(opcodes::OP_JUMP, 0)];
        prog.modes.push(Mode { start_offset: 0 });
        assert!(collect_tokens(&prog, b"x").is_err());
    }

    #[test]
    fn test_zero_length_tokens_forever_is_an_error() {
        let mut prog = CompiledProgram::new();
        prog.instructions = vec![ins(opcodes::OP_EMIT, 8), ins(opcodes::OP_JUMP, 0)];
        prog.modes.push(Mode { start_offset: 0 });
        assert!(collect_tokens(&prog, b"x").is_err());
    }

    #[test]
    fn test_bad_jump_target_is_an_error() {
        let mut prog = CompiledProgram::new();
        prog.instructions = vec![ins(opcodes::OP_JUMP, 99)];
        prog.modes.push(Mode { start_offset: 0 });
        assert!(collect_tokens(&prog, b"x").is_err());
    }

    #[test]
    fn test_missing_jump_or_keyword_table_is_an_error() {
        for opcode in [opcodes::OP_SWITCH_BYTE, opcodes::OP_KEYWORD_LOOKUP] {
            let mut prog = CompiledProgram::new();
            prog.instructions = vec![ins(opcode, 0), ins(opcodes::OP_HALT, 0)];
            prog.modes.push(Mode { start_offset: 0 });
            assert!(collect_tokens(&prog, b"x").is_err(), "opcode {opcode:#x}");
        }
    }

    #[test]
    fn test_unknown_opcode_is_an_error() {
        let mut prog = CompiledProgram::new();
        prog.instructions = vec![ins(0xEE, 0)];
        prog.modes.push(Mode { start_offset: 0 });
        assert!(collect_tokens(&prog, b"x").is_err());
    }

    /// A stale best match committed again and again moves `mark` past the input without
    /// reading it: the step budget must still end the loop.
    #[test]
    fn test_commit_past_the_input_is_an_error() {
        let mut prog = CompiledProgram::new();
        prog.dfa_tables.push(dfa_byte(b'a', false));
        prog.instructions = vec![
            ins(opcodes::OP_MARK, 0),                 // 0
            ins(opcodes::OP_DFA_RUN, 0),              // 1
            ins(opcodes::OP_SET_MATCH, packed(0, 3)), // 2
            ins(opcodes::OP_MARK, 0),                 // 3
            ins(opcodes::OP_COMMIT_BEST, 3),          // 4
        ];
        prog.modes.push(Mode { start_offset: 0 });
        assert!(collect_tokens(&prog, b"a").is_err());
    }

    /// A commit of a best match that ends past the input stops instead of moving `pos` there.
    #[test]
    fn test_commit_beyond_the_input_is_an_error() {
        let mut prog = CompiledProgram::new();
        prog.dfa_tables.push(dfa_byte(b'a', false));
        prog.instructions = vec![
            ins(opcodes::OP_MARK, 0),                 // 0
            ins(opcodes::OP_DFA_RUN, 0),              // 1
            ins(opcodes::OP_SET_MATCH, packed(0, 4)), // 2
            ins(opcodes::OP_COMMIT_BEST, 4),          // 3
            ins(opcodes::OP_EMIT, 8),                 // 4
            ins(opcodes::OP_JUMP, 3),                 // 5
        ];
        prog.modes.push(Mode { start_offset: 0 });
        assert!(collect_tokens(&prog, b"a").is_err());
    }

    #[test]
    fn test_token_iterator_reports_a_runtime_error() {
        let mut prog = CompiledProgram::new();
        prog.instructions = vec![ins(opcodes::OP_JUMP, 99)];
        prog.modes.push(Mode { start_offset: 0 });
        let mut iter = TokenIterator::new(&prog, b"x");
        assert_eq!(iter.next(), None);
        assert!(iter.error().is_some());

        let prog = create_simple_program();
        let mut iter = TokenIterator::new(&prog, b"a");
        assert_eq!(iter.by_ref().count(), 1);
        assert_eq!(iter.error(), None);
    }

    #[test]
    fn test_token_iterator() {
        let prog = create_simple_program();
        let iter = TokenIterator::new(&prog, b"aa");
        let tokens: Vec<_> = iter.collect();
        assert_eq!(tokens.len(), 2);
        assert_eq!(tokens[0], (1, 0, 1));
        assert_eq!(tokens[1], (1, 1, 1));
    }
}
