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
pub fn step(vm: &mut VmState) -> StepResult {
    let mut step_count = 0u32;

    while (vm.ip as usize) < vm.prog.instructions.len() {
        let instr = &vm.prog.instructions[vm.ip as usize];
        let arg = instr.arg();
        let opcode = instr.opcode;

        step_count += 1;
        if step_count > MAX_STEPS_PER_TOKEN {
            return StepResult::Halt;
        }

        // Handle OP_HALT specially
        if opcode == OP_HALT {
            return StepResult::Halt;
        }

        let (result, emit) = opcodes::execute(vm, opcode, arg);

        match result {
            VmResult::Emit => {
                if let Some(emit_result) = emit {
                    return StepResult::Emit(emit_result);
                }
            }
            VmResult::Halt => {
                return StepResult::Halt;
            }
            VmResult::Continue => {}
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

    Ok(tokens)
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
    use crate::types::{DfaTable, Instruction, Mode};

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
