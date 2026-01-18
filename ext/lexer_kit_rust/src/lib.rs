//! LexerKit Rust Extension
//!
//! High-performance VM for executing compiled lexer programs.
//! This is a Rust reimplementation of the C extension for benchmarking purposes.

mod dfa;
#[cfg(not(test))]
mod fast_stream;
#[cfg(test)]
pub mod fast_stream;  // テスト時は公開
mod opcodes;
#[cfg(test)]
mod safe_ptr;  // マクロによる安全なポインタ操作の例
mod stream;
mod trie;
mod types;
mod vm;

#[cfg(test)]
mod safety_test;

use magnus::{function, method, prelude::*, Error, RArray, RHash, RString, Ruby, Value};
use std::cell::RefCell;
use stream::TokenBuffer;
use types::{
    CompiledProgram, ConstantEntry, DfaTable, Instruction, JumpTable, KeywordEntry, KeywordTable,
    Mode,
};

/// Wrapper for CompiledProgram to make it shareable with Ruby
#[magnus::wrap(class = "LexerKit::IR::RustHandle", free_immediately, size)]
struct RustHandle {
    prog: RefCell<CompiledProgram>,
}

impl RustHandle {
    /// Load program from Ruby data hash
    fn load_from_ruby(rb_data: RHash) -> Result<Self, Error> {
        let prog = Self::parse_ruby_data(rb_data)?;
        Ok(Self {
            prog: RefCell::new(prog),
        })
    }

    /// Parse Ruby data hash into CompiledProgram
    fn parse_ruby_data(rb_data: RHash) -> Result<CompiledProgram, Error> {
        let ruby = Ruby::get().unwrap();
        let mut prog = CompiledProgram::new();

        // Instructions
        let rb_instructions: RString = rb_data
            .fetch::<_, RString>(ruby.sym_new("instructions"))?;
        let instr_bytes = unsafe { rb_instructions.as_slice() };
        let instr_count = instr_bytes.len() / 4;
        prog.instructions = (0..instr_count)
            .map(|i| Instruction::from_bytes(&instr_bytes[i * 4..(i + 1) * 4]))
            .collect();

        // DFA tables
        let rb_dfas: RArray = rb_data.fetch(ruby.sym_new("dfa_tables"))?;
        for i in 0..rb_dfas.len() {
            let rb_dfa: RHash = rb_dfas.entry(i as isize)?;
            let dfa = Self::parse_dfa_table(&ruby, rb_dfa)?;
            prog.dfa_tables.push(dfa);
        }

        // Jump tables
        let rb_jumps: RArray = rb_data.fetch(ruby.sym_new("jump_tables"))?;
        for i in 0..rb_jumps.len() {
            let rb_jt: RHash = rb_jumps.entry(i as isize)?;
            let jt = Self::parse_jump_table(&ruby, rb_jt)?;
            prog.jump_tables.push(jt);
        }

        // Keyword tables
        let rb_keywords: RArray = rb_data.fetch(ruby.sym_new("keyword_tables"))?;
        for i in 0..rb_keywords.len() {
            let rb_kt: RHash = rb_keywords.entry(i as isize)?;
            let kt = Self::parse_keyword_table(&ruby, rb_kt)?;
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

        // Transitions (big-endian u16 packed)
        let rb_trans: RString = rb_dfa.fetch(ruby.sym_new("transitions"))?;
        let trans_data = unsafe { rb_trans.as_slice() };
        let trans_size = (dfa.state_count as usize) * (dfa.class_count as usize);
        dfa.transitions = (0..trans_size)
            .map(|i| {
                let off = i * 2;
                if off + 2 <= trans_data.len() {
                    ((trans_data[off] as u16) << 8) | (trans_data[off + 1] as u16)
                } else {
                    0
                }
            })
            .collect();

        // Accept tokens (big-endian u16 packed)
        let rb_accept: RString = rb_dfa.fetch(ruby.sym_new("accept_tokens"))?;
        let accept_data = unsafe { rb_accept.as_slice() };
        dfa.accept_tokens = (0..dfa.state_count as usize)
            .map(|i| {
                let off = i * 2;
                if off + 2 <= accept_data.len() {
                    ((accept_data[off] as u16) << 8) | (accept_data[off + 1] as u16)
                } else {
                    0xFFFF
                }
            })
            .collect();

        Ok(dfa)
    }

    /// Parse jump table from Ruby hash
    fn parse_jump_table(ruby: &Ruby, rb_jt: RHash) -> Result<JumpTable, Error> {
        let mut jt = JumpTable::new();

        // Lookup table (big-endian u32 packed, 256 entries)
        let rb_lookup: RString = rb_jt.fetch(ruby.sym_new("lookup"))?;
        let lookup_data = unsafe { rb_lookup.as_slice() };
        for i in 0..256 {
            let off = i * 4;
            if off + 4 <= lookup_data.len() {
                jt.lookup[i] = ((lookup_data[off] as u32) << 24)
                    | ((lookup_data[off + 1] as u32) << 16)
                    | ((lookup_data[off + 2] as u32) << 8)
                    | (lookup_data[off + 3] as u32);
            }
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

    /// Tokenize input using the VM and yield tokens
    fn lex_native(&self, rb_bytes: RString) -> Result<RArray, Error> {
        let ruby = Ruby::get().unwrap();
        let bytes = unsafe { rb_bytes.as_slice() };
        let prog = self.prog.borrow();

        let tokens = vm::collect_tokens(&prog, bytes);

        let result = ruby.ary_new_capa(tokens.len());
        for (token_id, start, length) in tokens {
            let token = ruby.ary_new_from_values(&[
                ruby.into_value(token_id),
                ruby.into_value(start),
                ruby.into_value(length),
            ]);
            result.push(token)?;
        }

        Ok(result)
    }

    /// Tokenize input and yield each token to a block
    fn lex_native_block(&self, rb_bytes: RString) -> Result<Value, Error> {
        let ruby = Ruby::get().unwrap();
        let bytes = unsafe { rb_bytes.as_slice() };
        let prog = self.prog.borrow();

        let tokens = vm::collect_tokens(&prog, bytes);

        for (token_id, start, length) in tokens {
            let args = (
                ruby.into_value(token_id),
                ruby.into_value(start),
                ruby.into_value(length),
            );
            let _: Value = ruby.yield_values(args)?;
        }

        Ok(ruby.qnil().as_value())
    }

    /// Create a FastLexStream (rb-sys based, no RefCell overhead)
    /// Returns the raw VALUE which magnus will convert
    fn create_fast_stream(&self, rb_bytes: RString) -> Result<Value, Error> {
        use magnus::IntoValue;
        let prog = self.prog.borrow();

        // Set current program for fast_stream to use
        fast_stream::set_current_program(&*prog as *const CompiledProgram);

        // Create FastLexStream directly using rb-sys
        let ruby = Ruby::get().unwrap();
        let result = unsafe {
            let klass = rb_sys::rb_const_get(
                rb_sys::rb_const_get(
                    rb_sys::rb_cObject,
                    rb_sys::rb_intern(b"LexerKit\0".as_ptr() as *const _),
                ),
                rb_sys::rb_intern(b"FastLexStream\0".as_ptr() as *const _),
            );
            // Get the raw VALUE from RString
            let input_value: rb_sys::VALUE = std::mem::transmute(rb_bytes.into_value_with(&ruby));
            rb_sys::rb_funcall(
                klass,
                rb_sys::rb_intern(b"create\0".as_ptr() as *const _),
                2,
                rb_sys::Qnil as rb_sys::VALUE, // dummy handle, not used
                input_value,
            )
        };

        // Convert raw VALUE to magnus Value using transmute
        Ok(unsafe { std::mem::transmute::<rb_sys::VALUE, Value>(result) })
    }
}

/// Module for the Rust VM
struct RustVM;

impl RustVM {
    /// Create a new RustHandle from Ruby data
    fn load(rb_data: RHash) -> Result<RustHandle, Error> {
        RustHandle::load_from_ruby(rb_data)
    }
}

/// Optimized LexStream - stores tokens in Rust heap, minimal Ruby object creation
/// This matches the C implementation's LexStreamNative approach
#[magnus::wrap(class = "LexerKit::RustLexStream", free_immediately, size)]
struct RustLexStream {
    buffer: RefCell<TokenBuffer>,
}

impl RustLexStream {
    /// Create a new stream from a RustHandle and input bytes
    fn new(handle: &RustHandle, rb_bytes: RString) -> Result<Self, Error> {
        let bytes = unsafe { rb_bytes.as_slice() };
        let prog = handle.prog.borrow();
        let buffer = TokenBuffer::new(&prog, bytes);
        Ok(Self {
            buffer: RefCell::new(buffer),
        })
    }

    /// Check if at end of stream
    fn eof(&self) -> bool {
        self.buffer.borrow().eof()
    }

    /// Get current token_id
    fn token_id(&self) -> Option<i32> {
        self.buffer.borrow().token_id()
    }

    /// Get current start position
    fn start(&self) -> Option<i32> {
        self.buffer.borrow().start()
    }

    /// Get current token length
    fn len(&self) -> Option<i32> {
        self.buffer.borrow().len()
    }

    /// Peek ahead n tokens
    fn peek_token_id(&self, n: usize) -> Option<i32> {
        self.buffer.borrow().peek_token_id(n)
    }

    /// Advance to next token
    fn advance(&self) {
        self.buffer.borrow_mut().advance();
    }

    /// Get total token count
    fn count(&self) -> usize {
        self.buffer.borrow().count
    }

    /// Get current index
    fn index(&self) -> usize {
        self.buffer.borrow().index
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // Define LexerKit::IR module (should already exist from C extension)
    let lexer_kit = ruby.define_module("LexerKit")?;
    let ir = lexer_kit.define_module("IR")?;

    // Define RustHandle class
    let rust_handle = ir.define_class("RustHandle", ruby.class_object())?;
    rust_handle.define_singleton_method("load_from_ruby", function!(RustHandle::load_from_ruby, 1))?;
    rust_handle.define_method("lex_native", method!(RustHandle::lex_native, 1))?;
    rust_handle.define_method("lex_native_block", method!(RustHandle::lex_native_block, 1))?;
    rust_handle.define_method("create_fast_stream", method!(RustHandle::create_fast_stream, 1))?;

    // Define RustVM module
    let rust_vm = lexer_kit.define_module("RustVM")?;
    rust_vm.define_singleton_method("load", function!(RustVM::load, 1))?;

    // Define RustLexStream class (optimized stream with Rust-side storage)
    let rust_stream = lexer_kit.define_class("RustLexStream", ruby.class_object())?;
    rust_stream.define_singleton_method("new", function!(RustLexStream::new, 2))?;
    rust_stream.define_method("eof?", method!(RustLexStream::eof, 0))?;
    rust_stream.define_method("token_id", method!(RustLexStream::token_id, 0))?;
    rust_stream.define_method("start", method!(RustLexStream::start, 0))?;
    rust_stream.define_method("len", method!(RustLexStream::len, 0))?;
    rust_stream.define_method("peek_token_id", method!(RustLexStream::peek_token_id, 1))?;
    rust_stream.define_method("advance", method!(RustLexStream::advance, 0))?;
    rust_stream.define_method("count", method!(RustLexStream::count, 0))?;
    rust_stream.define_method("index", method!(RustLexStream::index, 0))?;

    // Initialize FastLexStream class (rb-sys based, no RefCell overhead)
    fast_stream::init_fast_stream();

    Ok(())
}
