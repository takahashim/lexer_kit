//! Deserializer for CompiledProgram from Ruby data structures
//!
//! This module handles the conversion of Ruby Hash/Array data into
//! the Rust CompiledProgram structure used by the VM.

use magnus::{Error, RArray, RHash, RString, Ruby};

use crate::types::{
    CompiledProgram, ConstantEntry, DfaTable, Instruction, JumpTable, KeywordEntry, KeywordTable,
    Mode,
};

/// Parse Ruby data hash into CompiledProgram
pub fn parse_ruby_data(rb_data: RHash) -> Result<CompiledProgram, Error> {
    let ruby = Ruby::get().unwrap();
    let mut prog = CompiledProgram::new();

    // Instructions
    let rb_instructions: RString = rb_data.fetch::<_, RString>(ruby.sym_new("instructions"))?;
    let instr_bytes = unsafe { rb_instructions.as_slice() };
    let instr_count = instr_bytes.len() / 4;
    prog.instructions = (0..instr_count)
        .map(|i| Instruction::from_bytes(&instr_bytes[i * 4..(i + 1) * 4]))
        .collect();

    // DFA tables
    let rb_dfas: RArray = rb_data.fetch(ruby.sym_new("dfa_tables"))?;
    for i in 0..rb_dfas.len() {
        let rb_dfa: RHash = rb_dfas.entry(i as isize)?;
        let dfa = parse_dfa_table(&ruby, rb_dfa)?;
        prog.dfa_tables.push(dfa);
    }

    // Jump tables
    let rb_jumps: RArray = rb_data.fetch(ruby.sym_new("jump_tables"))?;
    for i in 0..rb_jumps.len() {
        let rb_jt: RHash = rb_jumps.entry(i as isize)?;
        let jt = parse_jump_table(&ruby, rb_jt)?;
        prog.jump_tables.push(jt);
    }

    // Keyword tables
    let rb_keywords: RArray = rb_data.fetch(ruby.sym_new("keyword_tables"))?;
    for i in 0..rb_keywords.len() {
        let rb_kt: RHash = rb_keywords.entry(i as isize)?;
        let kt = parse_keyword_table(&ruby, rb_kt)?;
        prog.keyword_tables.push(kt);
    }

    // Constant pool
    let rb_pool: RArray = rb_data.fetch(ruby.sym_new("constant_pool"))?;
    for i in 0..rb_pool.len() {
        let rb_entry: RString = rb_pool.entry(i as isize)?;
        let data = unsafe { rb_entry.as_slice().to_vec() };
        prog.constant_pool.entries.push(ConstantEntry { data });
    }

    // Modes
    let rb_modes: RArray = rb_data.fetch(ruby.sym_new("modes"))?;
    for i in 0..rb_modes.len() {
        let rb_mode: RArray = rb_modes.entry(i as isize)?;
        let rb_name: RString = rb_mode.entry(0)?;
        let rb_offset: u32 = rb_mode.entry(1)?;

        let name = unsafe { rb_name.as_slice() };
        prog.modes.push(Mode {
            start_offset: rb_offset,
        });

        // Check for default mode
        if name == b"default" {
            prog.default_mode_offset = rb_offset;
        }
    }

    Ok(prog)
}

/// Parse DFA table from Ruby hash
fn parse_dfa_table(ruby: &Ruby, rb_dfa: RHash) -> Result<DfaTable, Error> {
    let mut dfa = DfaTable::new();

    dfa.state_count = rb_dfa.fetch::<_, u16>(ruby.sym_new("state_count"))?;
    dfa.class_count = rb_dfa.fetch::<_, u16>(ruby.sym_new("class_count"))?;

    // Byte class
    let rb_byte_class: RString = rb_dfa.fetch(ruby.sym_new("byte_class"))?;
    let byte_class_data = unsafe { rb_byte_class.as_slice() };
    if byte_class_data.len() < 256 {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "byte_class must be 256 bytes",
        ));
    }
    dfa.byte_class = byte_class_data[..256].to_vec();

    // Transitions (big-endian u16 packed) - validate size
    let rb_trans: RString = rb_dfa.fetch(ruby.sym_new("transitions"))?;
    let trans_data = unsafe { rb_trans.as_slice() };
    let trans_size = (dfa.state_count as usize) * (dfa.class_count as usize);
    let required_trans_bytes = trans_size * 2;
    if trans_data.len() < required_trans_bytes {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "transitions data too short",
        ));
    }
    dfa.transitions = (0..trans_size)
        .map(|i| {
            let off = i * 2;
            ((trans_data[off] as u16) << 8) | (trans_data[off + 1] as u16)
        })
        .collect();

    // Accept tokens (big-endian u16 packed) - validate size
    let rb_accept: RString = rb_dfa.fetch(ruby.sym_new("accept_tokens"))?;
    let accept_data = unsafe { rb_accept.as_slice() };
    let required_accept_bytes = (dfa.state_count as usize) * 2;
    if accept_data.len() < required_accept_bytes {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "accept_tokens must have state_count entries",
        ));
    }
    dfa.accept_tokens = (0..dfa.state_count as usize)
        .map(|i| {
            let off = i * 2;
            ((accept_data[off] as u16) << 8) | (accept_data[off + 1] as u16)
        })
        .collect();

    Ok(dfa)
}

/// Parse jump table from Ruby hash
fn parse_jump_table(ruby: &Ruby, rb_jt: RHash) -> Result<JumpTable, Error> {
    let mut jt = JumpTable::new();

    // Lookup table (big-endian u32 packed, 256 entries) - validate size
    let rb_lookup: RString = rb_jt.fetch(ruby.sym_new("lookup"))?;
    let lookup_data = unsafe { rb_lookup.as_slice() };
    if lookup_data.len() < 256 * 4 {
        return Err(Error::new(
            ruby.exception_arg_error(),
            "jump table lookup must be 1024 bytes",
        ));
    }
    for i in 0..256 {
        let off = i * 4;
        jt.lookup[i] = ((lookup_data[off] as u32) << 24)
            | ((lookup_data[off + 1] as u32) << 16)
            | ((lookup_data[off + 2] as u32) << 8)
            | (lookup_data[off + 3] as u32);
    }

    // Default offset
    let rb_default: Option<u32> = rb_jt.fetch(ruby.sym_new("default_offset")).ok();
    jt.default_offset = rb_default.unwrap_or(0);

    Ok(jt)
}

/// Parse keyword table from Ruby hash
fn parse_keyword_table(ruby: &Ruby, rb_kt: RHash) -> Result<KeywordTable, Error> {
    let base_token_id: u16 = rb_kt.fetch(ruby.sym_new("base_token_id"))?;
    let mut kt = KeywordTable::new(base_token_id);

    let rb_keywords: RArray = rb_kt.fetch(ruby.sym_new("keywords"))?;
    for i in 0..rb_keywords.len() {
        let rb_entry: RArray = rb_keywords.entry(i as isize)?;
        let rb_key: RString = rb_entry.entry(0)?;
        let token_id: u16 = rb_entry.entry(1)?;

        let keyword = unsafe { rb_key.as_slice().to_vec() };
        kt.entries.push(KeywordEntry { keyword, token_id });
    }

    Ok(kt)
}
