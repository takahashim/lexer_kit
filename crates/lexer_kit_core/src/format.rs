//! Reading a compiled program from its binary form.
//!
//! The binary form is the one `LexerKit::IR::Serializer` writes (magic `LKT1`,
//! format version 4) and the payload of an LKB1 container. All integers are
//! big-endian. The magic `LKT1` is unrelated to the LKT1 JSON container.
//!
//! ```text
//! magic "LKT1"  format_version u16  user_version u32
//! token_names   u16 count, (u16 len, bytes)*
//! mode_names    u16 count, (u16 len, bytes)*              in mode ID order
//! modes         u16 count, (u16 len, name, u32 offset)*   same names, same order
//! constant_pool u32 len, then: u16 count, (u32 len, bytes)*
//! dfa_tables    u16 count, (u32 len, table)*      see `read_dfa_table`
//! jump_tables   u16 count, (u32 len, table)*      see `read_jump_table`
//! keyword_tables u16 count, (u32 len, table)*     see `read_keyword_table`
//! token_meta    u16 count, (u16 token_id, u16 len, JSON bytes)*
//! instructions  u32 count, (u8 opcode, u24 arg)*
//! ```
//!
//! Decoding checks the structure: every length stays inside its section, every
//! section is consumed exactly, the input ends where the program ends, and
//! `modes` lists the names of `mode_names` in the same order. The last check
//! matters because `PUSH_MODE` operands are mode IDs (positions in
//! `mode_names`) while the VM finds a mode's offset by its position in `modes`;
//! a program whose two lists disagree would enter the wrong mode.
//!
//! It keeps the constant pool by position (no interning), so constant ids in the
//! instructions keep their meaning. It does not check the instructions' operands
//! (jump targets, table ids); the VM checks those when it runs them.
//!
//! Only format version 4 is read. Version 3 wrote constant lengths as u16 and
//! truncated longer constants; the Ruby side still reads version 3 artifacts
//! and hands the extension a version 4 binary.

use std::fmt;

use crate::opcodes::OP_PUSH_MODE;

use crate::types::{
    CompiledProgram, ConstantEntry, DfaTable, Instruction, JumpTable, KeywordEntry, KeywordTable,
    Mode, DFA_NO_ACCEPT,
};

/// The magic of the program binary.
pub const PROGRAM_MAGIC: &[u8; 4] = b"LKT1";
/// The format version this crate reads.
pub const PROGRAM_FORMAT_VERSION: u16 = 4;

/// Why a program binary was rejected, and where.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DecodeError {
    /// Offset in the input where the problem was found.
    pub offset: usize,
    pub reason: &'static str,
}

impl fmt::Display for DecodeError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "invalid program binary at byte {}: {}",
            self.offset, self.reason
        )
    }
}

impl std::error::Error for DecodeError {}

/// Decode a program binary (`IR::Serializer` format) into the VM's program.
pub fn decode_program(bytes: &[u8]) -> Result<CompiledProgram, DecodeError> {
    let mut r = Reader::new(bytes, 0);
    if r.take(4, "magic")? != PROGRAM_MAGIC {
        return Err(r.error_at(0, "bad magic (expected LKT1)"));
    }
    if r.u16("format version")? != PROGRAM_FORMAT_VERSION {
        return Err(r.error_at(4, "unsupported format version"));
    }
    r.u32("user version")?;

    let mut prog = CompiledProgram::new();

    skip_names(&mut r, "token names")?;
    let mut mode_names = Vec::new();
    for _ in 0..r.u16("mode name count")? {
        let at = r.pos;
        let name = r.short_bytes("mode name")?;
        if mode_names.contains(&name) {
            return Err(r.error_at(at, "mode names list a name twice"));
        }
        mode_names.push(name);
    }
    // POP_MODE on an empty stack returns to mode 0, and execution starts at the default
    // mode: the two must be the same mode.
    if mode_names.first().copied() != Some(&b"default"[..]) {
        return Err(r.error_at(r.pos, "mode 0 is not the default mode"));
    }

    let at = r.pos;
    let mode_count = r.u16("mode count")?;
    if mode_count as usize != mode_names.len() {
        return Err(r.error_at(at, "mode list does not match the mode names"));
    }
    for expected in &mode_names {
        let at = r.pos;
        let name = r.short_bytes("mode name")?;
        if name != *expected {
            return Err(r.error_at(at, "mode list is not in mode ID order"));
        }
        let offset = r.u32("mode offset")?;
        prog.modes.push(Mode {
            start_offset: offset,
        });
        if name == b"default" {
            prog.default_mode_offset = offset;
        }
    }

    let mut pool = r.section_u32("constant pool")?;
    let count = pool.u16("constant count")?;
    for _ in 0..count {
        let len = pool.u32("constant length")? as usize;
        let data = pool.take(len, "constant")?.to_vec();
        prog.constant_pool.entries.push(ConstantEntry { data });
    }
    pool.finish("trailing bytes after the constant pool")?;

    for _ in 0..r.u16("DFA table count")? {
        let mut t = r.section_u32("DFA table")?;
        prog.dfa_tables.push(read_dfa_table(&mut t)?);
        t.finish("trailing bytes after the DFA table")?;
    }
    for _ in 0..r.u16("jump table count")? {
        let mut t = r.section_u32("jump table")?;
        prog.jump_tables.push(read_jump_table(&mut t)?);
        t.finish("trailing bytes after the jump table")?;
    }
    for _ in 0..r.u16("keyword table count")? {
        let mut t = r.section_u32("keyword table")?;
        prog.keyword_tables.push(read_keyword_table(&mut t)?);
        t.finish("trailing bytes after the keyword table")?;
    }

    // Token metadata is for diagnostics on the Ruby side; the VM does not use it.
    for _ in 0..r.u16("token meta count")? {
        r.u16("token meta id")?;
        r.short_bytes("token meta")?;
    }

    let instruction_count = r.u32("instruction count")? as usize;
    let code_at = r.pos;
    let code = r.take_many(instruction_count, 4, "instructions")?;
    prog.instructions = code
        .as_chunks::<4>()
        .0
        .iter()
        .map(|b| Instruction::from_bytes(b))
        .collect();

    r.finish("trailing bytes after the program")?;
    check_modes(&r, &prog, code_at)?;
    Ok(prog)
}

/// Every mode starts inside the program, and every PUSH_MODE names a mode: the VM would
/// otherwise fall back to another mode without an error.
fn check_modes(r: &Reader<'_>, prog: &CompiledProgram, code_at: usize) -> Result<(), DecodeError> {
    if prog
        .modes
        .iter()
        .any(|m| m.start_offset as usize >= prog.instructions.len())
    {
        return Err(r.error_at(code_at, "a mode starts outside the instructions"));
    }
    for (i, instr) in prog.instructions.iter().enumerate() {
        if instr.opcode == OP_PUSH_MODE && instr.arg() as usize >= prog.modes.len() {
            return Err(r.error_at(code_at + i * 4, "PUSH_MODE names no mode"));
        }
    }
    Ok(())
}

fn skip_names(r: &mut Reader<'_>, what: &'static str) -> Result<(), DecodeError> {
    for _ in 0..r.u16(what)? {
        r.short_bytes(what)?;
    }
    Ok(())
}

/// `u16 state_count, u16 class_count, u8[256] byte_class,
/// u16[state_count * class_count] transitions, u16 accept_count, (u16 state, u16 token_id)*`
fn read_dfa_table(r: &mut Reader<'_>) -> Result<DfaTable, DecodeError> {
    let state_count = r.u16("DFA state count")?;
    let class_count = r.u16("DFA class count")?;
    let byte_class = r.take(256, "DFA byte classes")?.to_vec();

    // A class at or past class_count would read the next state's row.
    if byte_class.iter().any(|&c| u16::from(c) >= class_count) {
        return Err(r.error_at(r.pos - 256, "DFA byte class out of range"));
    }

    let cells = state_count as usize * class_count as usize;
    let at = r.pos;
    let transitions: Vec<u16> = r
        .take_many(cells, 2, "DFA transitions")?
        .as_chunks::<2>()
        .0
        .iter()
        .map(|b| u16::from_be_bytes(*b))
        .collect();
    if transitions.iter().any(|&t| t >= state_count) {
        return Err(r.error_at(at, "DFA transition out of range"));
    }

    let mut accept_tokens = vec![DFA_NO_ACCEPT; state_count as usize];
    for _ in 0..r.u16("DFA accept count")? {
        let at = r.pos;
        let state = r.u16("DFA accept state")? as usize;
        let token_id = r.u16("DFA accept token")?;
        let slot = accept_tokens
            .get_mut(state)
            .ok_or_else(|| r.error_at(at, "DFA accept state out of range"))?;
        *slot = token_id;
    }

    Ok(DfaTable {
        state_count,
        class_count,
        byte_class,
        transitions,
        accept_tokens,
    })
}

/// `u24 default_offset, u16 entry_count, (u8 byte, u24 offset)*`
fn read_jump_table(r: &mut Reader<'_>) -> Result<JumpTable, DecodeError> {
    let default_offset = r.u24("jump default")?;
    let mut table = JumpTable {
        lookup: [default_offset; 256],
        default_offset,
    };
    let mut seen = [false; 256];
    for _ in 0..r.u16("jump entry count")? {
        let at = r.pos;
        let byte = r.u8("jump byte")? as usize;
        let offset = r.u24("jump offset")?;
        if seen[byte] {
            return Err(r.error_at(at, "jump table lists a byte twice"));
        }
        seen[byte] = true;
        table.lookup[byte] = offset;
    }
    Ok(table)
}

/// `u16 base_token_id, u16 keyword_count, (u16 len, bytes, u16 token_id)*`
fn read_keyword_table(r: &mut Reader<'_>) -> Result<KeywordTable, DecodeError> {
    let mut table = KeywordTable::new(r.u16("keyword base token")?);
    for _ in 0..r.u16("keyword count")? {
        let keyword = r.short_bytes("keyword")?.to_vec();
        let token_id = r.u16("keyword token")?;
        table.entries.push(KeywordEntry { keyword, token_id });
    }
    Ok(table)
}

/// A cursor over one section of the input. `base` is the section's offset in
/// the whole input, so errors report positions in the input.
struct Reader<'a> {
    bytes: &'a [u8],
    base: usize,
    pos: usize,
}

impl<'a> Reader<'a> {
    fn new(bytes: &'a [u8], base: usize) -> Self {
        Self {
            bytes,
            base,
            pos: 0,
        }
    }

    fn error_at(&self, pos: usize, reason: &'static str) -> DecodeError {
        DecodeError {
            offset: self.base + pos,
            reason,
        }
    }

    fn take(&mut self, len: usize, what: &'static str) -> Result<&'a [u8], DecodeError> {
        let end = self
            .pos
            .checked_add(len)
            .filter(|&end| end <= self.bytes.len())
            .ok_or_else(|| self.error_at(self.pos, what))?;
        let slice = &self.bytes[self.pos..end];
        self.pos = end;
        Ok(slice)
    }

    fn take_many(
        &mut self,
        count: usize,
        size: usize,
        what: &'static str,
    ) -> Result<&'a [u8], DecodeError> {
        let len = count
            .checked_mul(size)
            .ok_or_else(|| self.error_at(self.pos, what))?;
        self.take(len, what)
    }

    fn u8(&mut self, what: &'static str) -> Result<u8, DecodeError> {
        Ok(self.take(1, what)?[0])
    }

    fn u16(&mut self, what: &'static str) -> Result<u16, DecodeError> {
        let b = self.take(2, what)?;
        Ok(u16::from_be_bytes([b[0], b[1]]))
    }

    fn u24(&mut self, what: &'static str) -> Result<u32, DecodeError> {
        let b = self.take(3, what)?;
        Ok(u32::from_be_bytes([0, b[0], b[1], b[2]]))
    }

    fn u32(&mut self, what: &'static str) -> Result<u32, DecodeError> {
        let b = self.take(4, what)?;
        Ok(u32::from_be_bytes([b[0], b[1], b[2], b[3]]))
    }

    /// `u16 len, bytes`
    fn short_bytes(&mut self, what: &'static str) -> Result<&'a [u8], DecodeError> {
        let len = self.u16(what)? as usize;
        self.take(len, what)
    }

    /// `u32 len, bytes` as a reader of its own.
    fn section_u32(&mut self, what: &'static str) -> Result<Reader<'a>, DecodeError> {
        let len = self.u32(what)? as usize;
        let base = self.base + self.pos;
        Ok(Reader::new(self.take(len, what)?, base))
    }

    /// The section must be consumed exactly.
    fn finish(&self, reason: &'static str) -> Result<(), DecodeError> {
        if self.pos == self.bytes.len() {
            Ok(())
        } else {
            Err(self.error_at(self.pos, reason))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A program binary built by hand, in the layout `IR::Serializer` writes.
    fn sample() -> Vec<u8> {
        program(
            &[b"ab".to_vec(), b"ab".to_vec()],
            &[(b"default", 0), (b"str", 5)],
        )
    }

    /// Six HALTs, so that mode `str` (offset 5) starts inside the program.
    const HALTS: [[u8; 4]; 6] = [[0xFF, 0, 0, 0]; 6];

    /// The sample program with the given constant pool and mode list. The mode
    /// names are always `["default", "str"]`.
    fn program(constants: &[Vec<u8>], modes: &[(&[u8], u32)]) -> Vec<u8> {
        program_with(constants, modes, &[b"default", b"str"], &HALTS)
    }

    fn program_with(
        constants: &[Vec<u8>],
        modes: &[(&[u8], u32)],
        mode_names: &[&[u8]],
        code: &[[u8; 4]],
    ) -> Vec<u8> {
        let mut b = Vec::new();
        b.extend_from_slice(b"LKT1");
        b.extend_from_slice(&4u16.to_be_bytes());
        b.extend_from_slice(&7u32.to_be_bytes());
        // token names: ["A"]
        b.extend_from_slice(&1u16.to_be_bytes());
        b.extend_from_slice(&1u16.to_be_bytes());
        b.extend_from_slice(b"A");
        b.extend_from_slice(&(mode_names.len() as u16).to_be_bytes());
        for name in mode_names {
            b.extend_from_slice(&(name.len() as u16).to_be_bytes());
            b.extend_from_slice(name);
        }
        // modes
        b.extend_from_slice(&(modes.len() as u16).to_be_bytes());
        for (name, offset) in modes {
            b.extend_from_slice(&(name.len() as u16).to_be_bytes());
            b.extend_from_slice(name);
            b.extend_from_slice(&offset.to_be_bytes());
        }
        // constant pool (the sample's duplicate "ab" keeps its own id)
        let mut pool = Vec::new();
        pool.extend_from_slice(&(constants.len() as u16).to_be_bytes());
        for c in constants {
            pool.extend_from_slice(&(c.len() as u32).to_be_bytes());
            pool.extend_from_slice(c);
        }
        b.extend_from_slice(&(pool.len() as u32).to_be_bytes());
        b.extend_from_slice(&pool);
        // one DFA table: 2 states, 1 class, state 1 accepts token 8
        let mut dfa = Vec::new();
        dfa.extend_from_slice(&2u16.to_be_bytes());
        dfa.extend_from_slice(&1u16.to_be_bytes());
        dfa.extend_from_slice(&[0u8; 256]);
        dfa.extend_from_slice(&0u16.to_be_bytes());
        dfa.extend_from_slice(&1u16.to_be_bytes());
        dfa.extend_from_slice(&1u16.to_be_bytes());
        dfa.extend_from_slice(&1u16.to_be_bytes());
        dfa.extend_from_slice(&8u16.to_be_bytes());
        b.extend_from_slice(&1u16.to_be_bytes());
        b.extend_from_slice(&(dfa.len() as u32).to_be_bytes());
        b.extend_from_slice(&dfa);
        // one jump table: default 3, b'a' -> 4
        let jump = [0, 0, 3, 0, 1, b'a', 0, 0, 4];
        b.extend_from_slice(&1u16.to_be_bytes());
        b.extend_from_slice(&(jump.len() as u32).to_be_bytes());
        b.extend_from_slice(&jump);
        // one keyword table: base 8, "if" -> 9
        let keyword = [0, 8, 0, 1, 0, 2, b'i', b'f', 0, 9];
        b.extend_from_slice(&1u16.to_be_bytes());
        b.extend_from_slice(&(keyword.len() as u32).to_be_bytes());
        b.extend_from_slice(&keyword);
        // token meta: {8 => {}}
        b.extend_from_slice(&1u16.to_be_bytes());
        b.extend_from_slice(&8u16.to_be_bytes());
        b.extend_from_slice(&2u16.to_be_bytes());
        b.extend_from_slice(b"{}");
        b.extend_from_slice(&(code.len() as u32).to_be_bytes());
        for instr in code {
            b.extend_from_slice(instr);
        }
        b
    }

    #[test]
    fn decodes_every_section() {
        let prog = decode_program(&sample()).unwrap();
        assert_eq!(prog.modes.len(), 2);
        assert_eq!(prog.modes[1].start_offset, 5);
        assert_eq!(prog.default_mode_offset, 0);
        assert_eq!(prog.constant_pool.entries.len(), 2);
        assert_eq!(prog.constant_pool.get(1), Some(&b"ab"[..]));
        let dfa = &prog.dfa_tables[0];
        assert_eq!((dfa.state_count, dfa.class_count), (2, 1));
        assert_eq!(dfa.accept_tokens, vec![DFA_NO_ACCEPT, 8]);
        let jump = &prog.jump_tables[0];
        assert_eq!(jump.default_offset, 3);
        assert_eq!(jump.lookup[b'a' as usize], 4);
        assert_eq!(jump.lookup[b'b' as usize], 3);
        let keywords = &prog.keyword_tables[0];
        assert_eq!(keywords.base_token_id, 8);
        assert_eq!(keywords.entries[0].keyword, b"if");
        assert_eq!(keywords.entries[0].token_id, 9);
        assert_eq!(prog.instructions.len(), 6);
        assert_eq!(prog.instructions[0].opcode, 0xFF);
    }

    #[test]
    fn every_truncation_is_an_error() {
        let bytes = sample();
        for len in 0..bytes.len() {
            assert!(
                decode_program(&bytes[..len]).is_err(),
                "prefix of {len} bytes"
            );
        }
    }

    #[test]
    fn trailing_bytes_are_an_error() {
        let mut bytes = sample();
        bytes.push(0);
        let err = decode_program(&bytes).unwrap_err();
        assert_eq!(err.offset, bytes.len() - 1);
    }

    #[test]
    fn corrupted_bytes_never_panic() {
        let bytes = sample();
        for i in 0..bytes.len() {
            for v in [0x00, 0x01, 0x7F, 0xFF] {
                let mut b = bytes.clone();
                b[i] = v;
                let _ = decode_program(&b);
            }
        }
    }

    #[test]
    fn rejects_an_accept_state_out_of_range() {
        let mut bytes = sample();
        // The accept entry `(1, 8)` of the DFA table: make the state 2 (of 2 states).
        let at = bytes
            .windows(4)
            .position(|w| w == [0, 1, 0, 8])
            .expect("accept entry");
        bytes[at + 1] = 2;
        assert_eq!(
            decode_program(&bytes).unwrap_err().reason,
            "DFA accept state out of range"
        );
    }

    #[test]
    fn rejects_other_magic_and_versions() {
        let mut bytes = sample();
        bytes[0] = b'X';
        assert_eq!(decode_program(&bytes).unwrap_err().offset, 0);
        // Version 3 (u16 constant lengths) is read by the Ruby side only.
        for version in [2, 3, 5] {
            let mut bytes = sample();
            bytes[5] = version;
            let err = decode_program(&bytes).unwrap_err();
            assert_eq!((err.offset, err.reason), (4, "unsupported format version"));
        }
    }

    #[test]
    fn reads_a_constant_longer_than_u16() {
        let big = vec![0xAB; 65_536];
        let bytes = program(std::slice::from_ref(&big), &[(b"default", 0), (b"str", 5)]);
        let prog = decode_program(&bytes).unwrap();
        assert_eq!(prog.constant_pool.get(0), Some(&big[..]));
    }

    #[test]
    fn rejects_a_mode_list_out_of_mode_id_order() {
        let bytes = program(&[], &[(b"str", 5), (b"default", 0)]);
        assert_eq!(
            decode_program(&bytes).unwrap_err().reason,
            "mode list is not in mode ID order"
        );
        let bytes = program(&[], &[(b"default", 0)]);
        assert_eq!(
            decode_program(&bytes).unwrap_err().reason,
            "mode list does not match the mode names"
        );
    }

    fn reason(bytes: &[u8]) -> &'static str {
        decode_program(bytes).unwrap_err().reason
    }

    #[test]
    fn rejects_mode_lists_the_vm_would_misread() {
        let modes: &[(&[u8], u32)] = &[(b"str", 0), (b"default", 1)];
        let bytes = program_with(&[], modes, &[b"str", b"default"], &HALTS);
        assert_eq!(reason(&bytes), "mode 0 is not the default mode");

        let modes: &[(&[u8], u32)] = &[(b"default", 0), (b"default", 1)];
        let bytes = program_with(&[], modes, &[b"default", b"default"], &HALTS);
        assert_eq!(reason(&bytes), "mode names list a name twice");

        let bytes = program(&[], &[(b"default", 0), (b"str", 6)]);
        assert_eq!(reason(&bytes), "a mode starts outside the instructions");
    }

    #[test]
    fn rejects_a_push_of_a_mode_that_does_not_exist() {
        let modes: &[(&[u8], u32)] = &[(b"default", 0), (b"str", 1)];
        let names: &[&[u8]] = &[b"default", b"str"];
        let push = |m: u8| [[OP_PUSH_MODE, 0, 0, m], [0xFF, 0, 0, 0]];
        assert!(decode_program(&program_with(&[], modes, names, &push(1))).is_ok());
        assert_eq!(
            reason(&program_with(&[], modes, names, &push(2))),
            "PUSH_MODE names no mode"
        );
    }

    #[test]
    fn rejects_dfa_classes_and_transitions_out_of_range() {
        // The sample DFA has 2 states and 1 class; its 256 byte classes follow `0, 2, 0, 1`.
        let bytes = sample();
        let classes = bytes
            .windows(4)
            .position(|w| w == [0, 2, 0, 1])
            .expect("DFA header")
            + 4;

        let mut b = bytes.clone();
        b[classes + b'x' as usize] = 1;
        assert_eq!(reason(&b), "DFA byte class out of range");

        let mut b = bytes.clone();
        b[classes + 257] = 2; // the second transition (state 1, class 0)
        assert_eq!(reason(&b), "DFA transition out of range");
    }
}
