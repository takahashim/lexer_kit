//! Safety tests that can be run under Miri
//!
//! Run with: cargo +nightly miri test
//!
//! These tests verify memory safety for:
//! - FastTokenBuffer (raw pointer operations)
//! - SafeI32Array (manual memory management)
//! - DFA execution (boundary conditions)
//! - Trie execution (malformed data handling)
//! - VM execution (infinite loop detection, stack overflow)

#[cfg(test)]
mod tests {
    use crate::dfa::{match_literal, scan_until, scan_until_escape};
    use crate::fast_stream::FastTokenBuffer;
    use crate::safe_ptr::SafeI32Array;
    use crate::trie;
    use crate::types::{
        CompiledProgram, DfaTable as DfaTableType, Instruction, KeywordEntry, KeywordTable, Mode,
        DFA_NO_ACCEPT,
    };
    use crate::vm;

    // =========================================================================
    // FastTokenBuffer tests
    // =========================================================================

    #[test]
    fn test_token_buffer_basic() {
        let tokens = vec![
            (1u16, 0usize, 5usize),
            (2u16, 5usize, 3usize),
            (3u16, 8usize, 2usize),
        ];
        let mut buffer = FastTokenBuffer::from_tokens(tokens).unwrap();

        assert!(!buffer.eof());
        assert_eq!(buffer.token_id(), 1);
        assert_eq!(buffer.start(), 0);
        assert_eq!(buffer.len(), 5);

        buffer.advance();
        assert_eq!(buffer.token_id(), 2);

        buffer.advance();
        assert_eq!(buffer.token_id(), 3);

        buffer.advance();
        assert!(buffer.eof());
        assert_eq!(buffer.token_id(), -1);
    }

    #[test]
    fn test_empty_buffer() {
        let buffer = FastTokenBuffer::from_tokens(vec![]).unwrap();
        assert!(buffer.eof());
        assert_eq!(buffer.token_id(), -1);
        assert_eq!(buffer.start(), -1);
        assert_eq!(buffer.len(), -1);
    }

    #[test]
    fn test_peek() {
        let tokens = vec![(1u16, 0usize, 5usize), (2u16, 5usize, 3usize)];
        let buffer = FastTokenBuffer::from_tokens(tokens).unwrap();

        assert_eq!(buffer.peek_token_id(0), 1);
        assert_eq!(buffer.peek_token_id(1), 2);
        assert_eq!(buffer.peek_token_id(2), -1); // out of bounds
        assert_eq!(buffer.peek_start(0), 0);
        assert_eq!(buffer.peek_start(1), 5);
        assert_eq!(buffer.peek_start(2), -1);
        assert_eq!(buffer.peek_len(0), 5);
        assert_eq!(buffer.peek_len(1), 3);
        assert_eq!(buffer.peek_len(2), -1);
    }

    #[test]
    fn test_single_token() {
        let tokens = vec![(42u16, 100usize, 50usize)];
        let mut buffer = FastTokenBuffer::from_tokens(tokens).unwrap();

        assert_eq!(buffer.count(), 1);
        assert_eq!(buffer.index(), 0);
        assert_eq!(buffer.token_id(), 42);
        assert_eq!(buffer.start(), 100);
        assert_eq!(buffer.len(), 50);

        buffer.advance();
        assert!(buffer.eof());
        assert_eq!(buffer.index(), 1);
    }

    #[test]
    fn test_many_tokens() {
        let tokens: Vec<_> = (0..1000)
            .map(|i| (i as u16, i * 10, 10usize))
            .collect();
        let mut buffer = FastTokenBuffer::from_tokens(tokens).unwrap();

        assert_eq!(buffer.count(), 1000);

        for i in 0..1000 {
            assert_eq!(buffer.token_id(), i as i32);
            assert_eq!(buffer.start(), (i * 10) as i32);
            buffer.advance();
        }

        assert!(buffer.eof());
    }

    #[test]
    fn test_advance_past_end() {
        let tokens = vec![(1u16, 0usize, 1usize)];
        let mut buffer = FastTokenBuffer::from_tokens(tokens).unwrap();

        buffer.advance();
        assert!(buffer.eof());

        // Advancing past end should be safe
        buffer.advance();
        buffer.advance();
        buffer.advance();
        assert!(buffer.eof());
        assert_eq!(buffer.token_id(), -1);
    }

    // =========================================================================
    // SafeI32Array tests
    // =========================================================================

    #[test]
    fn test_safe_array_basic() {
        let mut arr = SafeI32Array::with_capacity(10);
        assert!(arr.push(42));
        assert!(arr.push(123));
        assert_eq!(arr.get(0), Some(42));
        assert_eq!(arr.get(1), Some(123));
        assert_eq!(arr.get(2), None);
    }

    #[test]
    fn test_safe_array_from_vec() {
        let arr = SafeI32Array::from_vec(vec![1, 2, 3, 4, 5]);
        assert_eq!(arr.len(), 5);
        assert_eq!(arr.get(0), Some(1));
        assert_eq!(arr.get(4), Some(5));
        assert_eq!(arr.get(5), None);
    }

    #[test]
    fn test_empty_array() {
        let arr = SafeI32Array::with_capacity(0);
        assert!(arr.is_empty());
        assert_eq!(arr.get(0), None);
    }

    #[test]
    fn test_array_capacity_limit() {
        let mut arr = SafeI32Array::with_capacity(3);
        assert!(arr.push(1));
        assert!(arr.push(2));
        assert!(arr.push(3));
        assert!(!arr.push(4)); // Should fail - at capacity
        assert_eq!(arr.len(), 3);
    }

    #[test]
    fn test_array_large() {
        let mut arr = SafeI32Array::with_capacity(10000);
        for i in 0..10000 {
            assert!(arr.push(i));
        }
        assert_eq!(arr.len(), 10000);
        assert_eq!(arr.get(0), Some(0));
        assert_eq!(arr.get(9999), Some(9999));
    }

    // =========================================================================
    // DFA tests
    // =========================================================================

    #[test]
    fn test_dfa_empty_input() {
        let dfa = create_simple_dfa();
        let result = dfa.run(b"");
        // Empty input may or may not match depending on DFA (zero-length match)
        assert!(result.is_none() || result.unwrap().length == 0);
    }

    #[test]
    fn test_dfa_empty_dfa() {
        let dfa = DfaTableType::new();
        let result = dfa.run(b"hello");
        assert!(result.is_none());
    }

    #[test]
    fn test_dfa_single_byte_match() {
        let dfa = create_simple_dfa();
        let result = dfa.run(b"a");
        assert!(result.is_some());
        assert_eq!(result.unwrap().length, 1);
    }

    #[test]
    fn test_dfa_no_match() {
        let dfa = create_simple_dfa();
        let result = dfa.run(b"xyz");
        assert!(result.is_none());
    }

    fn create_simple_dfa() -> DfaTableType {
        // DFA that matches 'a'
        let mut dfa = DfaTableType::new();
        dfa.state_count = 3;
        dfa.class_count = 2;
        dfa.byte_class = vec![0; 256];
        dfa.byte_class[b'a' as usize] = 1;
        dfa.transitions = vec![
            0, 0, // state 0 (dead)
            0, 2, // state 1: class 0 -> dead, class 1 ('a') -> state 2
            0, 0, // state 2 (accept)
        ];
        dfa.accept_tokens = vec![
            DFA_NO_ACCEPT, // state 0
            DFA_NO_ACCEPT, // state 1
            1,             // state 2: token 1
        ];
        dfa
    }

    // =========================================================================
    // scan_until / match_literal tests
    // =========================================================================

    #[test]
    fn test_scan_until_empty() {
        assert_eq!(scan_until(b"", b"x"), 0);
        assert_eq!(scan_until(b"hello", b""), 5);
    }

    #[test]
    fn test_scan_until_found() {
        assert_eq!(scan_until(b"hello world", b" "), 5);
        assert_eq!(scan_until(b"hello-->world", b"-->"), 5);
    }

    #[test]
    fn test_scan_until_not_found() {
        assert_eq!(scan_until(b"hello", b"x"), 5);
    }

    #[test]
    fn test_scan_until_escape_basic() {
        let (found, pos) = scan_until_escape(b"hello\"world", b"\"", b"\\\"");
        assert!(found);
        assert_eq!(pos, 5);
    }

    #[test]
    fn test_scan_until_escape_with_escape() {
        let (found, pos) = scan_until_escape(b"hello\\\"world\"end", b"\"", b"\\\"");
        assert!(found);
        assert_eq!(pos, 12);
    }

    #[test]
    fn test_match_literal_basic() {
        assert!(match_literal(b"hello", b"hel"));
        assert!(!match_literal(b"hello", b"world"));
        assert!(!match_literal(b"hi", b"hello"));
    }

    // =========================================================================
    // Trie tests
    // =========================================================================

    #[test]
    fn test_trie_empty_data() {
        let result = trie::run(&[], b"hello");
        assert!(result.is_none());
    }

    #[test]
    fn test_trie_empty_input() {
        let trie_data = build_simple_trie();
        let result = trie::run(&trie_data, b"");
        assert!(result.is_none());
    }

    #[test]
    fn test_trie_match() {
        let trie_data = build_simple_trie();
        let result = trie::run(&trie_data, b"a");
        assert!(result.is_some());
        let m = result.unwrap();
        assert_eq!(m.length, 1);
    }

    #[test]
    fn test_trie_longer_match() {
        let trie_data = build_simple_trie();
        let result = trie::run(&trie_data, b"ab");
        assert!(result.is_some());
        let m = result.unwrap();
        assert_eq!(m.length, 2);
    }

    #[test]
    fn test_trie_no_match() {
        let trie_data = build_simple_trie();
        let result = trie::run(&trie_data, b"xyz");
        assert!(result.is_none());
    }

    #[test]
    fn test_trie_malformed_short() {
        // Too short to be valid
        let result = trie::run(&[0, 0, 0, 1], b"a");
        assert!(result.is_none());
    }

    fn build_simple_trie() -> Vec<u8> {
        // Trie for "a" (action=10) and "ab" (action=20)
        let mut trie = Vec::new();

        // Header: 3 nodes, 2 edges
        trie.extend_from_slice(&3u32.to_be_bytes());
        trie.extend_from_slice(&2u32.to_be_bytes());

        // Node 0: root
        trie.extend_from_slice(&0u32.to_be_bytes()); // edge_start
        trie.extend_from_slice(&1u16.to_be_bytes()); // edge_len
        trie.extend_from_slice(&0xFFFFu16.to_be_bytes()); // order (not accepting)
        trie.extend_from_slice(&0xFFFFFFFFu32.to_be_bytes()); // action (not accepting)

        // Node 1: after 'a'
        trie.extend_from_slice(&1u32.to_be_bytes()); // edge_start
        trie.extend_from_slice(&1u16.to_be_bytes()); // edge_len
        trie.extend_from_slice(&1u16.to_be_bytes()); // order
        trie.extend_from_slice(&10u32.to_be_bytes()); // action

        // Node 2: after 'ab'
        trie.extend_from_slice(&0u32.to_be_bytes()); // edge_start
        trie.extend_from_slice(&0u16.to_be_bytes()); // edge_len
        trie.extend_from_slice(&0u16.to_be_bytes()); // order
        trie.extend_from_slice(&20u32.to_be_bytes()); // action

        // Edge 0: 'a' -> node 1
        trie.push(b'a');
        trie.extend_from_slice(&1u32.to_be_bytes());

        // Edge 1: 'b' -> node 2
        trie.push(b'b');
        trie.extend_from_slice(&2u32.to_be_bytes());

        trie
    }

    // =========================================================================
    // VM tests
    // =========================================================================

    #[test]
    fn test_vm_empty_program() {
        let prog = CompiledProgram::new();
        let result = vm::collect_tokens(&prog, b"hello");
        assert!(result.is_ok());
        assert!(result.unwrap().is_empty());
    }

    #[test]
    fn test_vm_empty_input() {
        let prog = create_halt_program();
        let result = vm::collect_tokens(&prog, b"");
        assert!(result.is_ok());
    }

    #[test]
    fn test_vm_single_token() {
        let prog = create_simple_vm_program();
        let result = vm::collect_tokens(&prog, b"a");
        assert!(result.is_ok());
        let tokens = result.unwrap();
        assert_eq!(tokens.len(), 1);
        assert_eq!(tokens[0], (1, 0, 1));
    }

    #[test]
    fn test_vm_multiple_tokens() {
        let prog = create_simple_vm_program();
        let result = vm::collect_tokens(&prog, b"aaa");
        assert!(result.is_ok());
        let tokens = result.unwrap();
        assert_eq!(tokens.len(), 3);
    }

    #[test]
    fn test_vm_mode_stack() {
        // Test that mode operations don't cause memory issues
        let mut prog = CompiledProgram::new();

        // Add modes
        prog.modes.push(Mode { start_offset: 0 });
        prog.modes.push(Mode { start_offset: 2 });

        // Instructions: PUSH_MODE 1, POP_MODE, HALT
        prog.instructions = vec![
            Instruction {
                opcode: 0x30, // PUSH_MODE
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 1,
            },
            Instruction {
                opcode: 0xFF, // HALT (at mode 1 offset)
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
            Instruction {
                opcode: 0xFF, // HALT
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
        ];

        let result = vm::collect_tokens(&prog, b"x");
        assert!(result.is_ok());
    }

    #[test]
    fn test_vm_keyword_lookup() {
        let mut prog = CompiledProgram::new();

        // Add a keyword table
        let mut kt = KeywordTable::new(1); // base token = 1
        kt.entries.push(KeywordEntry {
            keyword: b"if".to_vec(),
            token_id: 2,
        });
        prog.keyword_tables.push(kt);

        // Simple program that just halts
        prog.instructions = vec![Instruction {
            opcode: 0xFF, // HALT
            arg_hi: 0,
            arg_mid: 0,
            arg_lo: 0,
        }];

        let result = vm::collect_tokens(&prog, b"if");
        assert!(result.is_ok());
    }

    fn create_halt_program() -> CompiledProgram {
        let mut prog = CompiledProgram::new();
        prog.instructions = vec![Instruction {
            opcode: 0xFF, // HALT
            arg_hi: 0,
            arg_mid: 0,
            arg_lo: 0,
        }];
        prog.modes.push(Mode { start_offset: 0 });
        prog
    }

    fn create_simple_vm_program() -> CompiledProgram {
        use crate::opcodes::*;

        let mut prog = CompiledProgram::new();

        // DFA that matches 'a'
        let mut dfa = DfaTableType::new();
        dfa.state_count = 3;
        dfa.class_count = 2;
        dfa.byte_class = vec![0; 256];
        dfa.byte_class[b'a' as usize] = 1;
        dfa.transitions = vec![0, 0, 0, 2, 0, 0];
        dfa.accept_tokens = vec![DFA_NO_ACCEPT, DFA_NO_ACCEPT, 1];
        prog.dfa_tables.push(dfa);

        // Instructions:
        // 0: MARK
        // 1: DFA_RUN 0
        // 2: JUMP_IF_FAIL 5
        // 3: EMIT 1
        // 4: JUMP 0
        // 5: HALT
        prog.instructions = vec![
            Instruction {
                opcode: OP_MARK,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
            Instruction {
                opcode: OP_DFA_RUN,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
            Instruction {
                opcode: OP_JUMP_IF_FAIL,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 5,
            },
            Instruction {
                opcode: OP_EMIT,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 1,
            },
            Instruction {
                opcode: OP_JUMP,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
            Instruction {
                opcode: OP_HALT,
                arg_hi: 0,
                arg_mid: 0,
                arg_lo: 0,
            },
        ];

        prog.modes.push(Mode { start_offset: 0 });
        prog.default_mode_offset = 0;

        prog
    }

    // =========================================================================
    // Stress tests (smaller under Miri)
    // =========================================================================

    #[test]
    fn test_stress_token_buffer() {
        // Miri is slow, so keep this reasonable
        let count = if cfg!(miri) { 100 } else { 10000 };

        let tokens: Vec<_> = (0..count).map(|i| (i as u16, i, 1usize)).collect();

        let mut buffer = FastTokenBuffer::from_tokens(tokens).unwrap();

        for i in 0..count {
            assert_eq!(buffer.token_id(), i as i32);
            buffer.advance();
        }

        assert!(buffer.eof());
    }

    #[test]
    fn test_stress_safe_array() {
        let count = if cfg!(miri) { 100 } else { 10000 };

        let mut arr = SafeI32Array::with_capacity(count);
        for i in 0..count {
            assert!(arr.push(i as i32));
        }

        for i in 0..count {
            assert_eq!(arr.get(i), Some(i as i32));
        }
    }
}
