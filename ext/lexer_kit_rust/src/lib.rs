//! LexerKit Rust Extension
//!
//! High-performance VM for executing compiled lexer programs.
//! This is a Rust reimplementation of the C extension for benchmarking purposes.

#[cfg(not(test))]
mod dfa;
#[cfg(test)]
pub mod dfa; // テスト時は公開
#[cfg(not(test))]
mod fast_stream;
#[cfg(test)]
pub mod fast_stream; // テスト時は公開
#[cfg(not(test))]
mod opcodes;
#[cfg(test)]
pub mod opcodes; // テスト時は公開
#[cfg(test)]
pub mod safe_ptr; // マクロによる安全なポインタ操作の例
#[cfg(not(test))]
mod trie;
#[cfg(test)]
pub mod trie; // テスト時は公開
#[cfg(not(test))]
mod types;
#[cfg(test)]
pub mod types; // テスト時は公開
#[cfg(not(test))]
mod vm;
#[cfg(test)]
pub mod vm; // テスト時は公開

#[cfg(test)]
mod safety_test;

use magnus::{
    function, method, prelude::*, Error, IntoValue, RArray, RHash, RString, Ruby, TryConvert, Value,
};
use std::cell::RefCell;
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

    /// Tokenize input using the VM and yield tokens
    fn lex_native(&self, rb_bytes: RString) -> Result<RArray, Error> {
        let ruby = Ruby::get().unwrap();
        let bytes = unsafe { rb_bytes.as_slice() };
        let prog = self.prog.borrow();

        let tokens = vm::collect_tokens(&prog, bytes)
            .map_err(|e| Error::new(ruby.exception_runtime_error(), e))?;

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

        let tokens = vm::collect_tokens(&prog, bytes)
            .map_err(|e| Error::new(ruby.exception_runtime_error(), e))?;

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
                    rb_sys::rb_intern(c"LexerKit".as_ptr()),
                ),
                rb_sys::rb_intern(c"FastLexStream".as_ptr()),
            );
            // Get the raw VALUE from RString
            let input_value: rb_sys::VALUE = std::mem::transmute(rb_bytes.into_value_with(&ruby));
            rb_sys::rb_funcall(
                klass,
                rb_sys::rb_intern(c"create".as_ptr()),
                2,
                rb_sys::Qnil as rb_sys::VALUE, // dummy handle, not used
                input_value,
            )
        };

        // Convert raw VALUE to magnus Value using transmute
        Ok(unsafe { std::mem::transmute::<rb_sys::VALUE, Value>(result) })
    }
}

/// Internal variable name for Rust handle (non-@ name, inaccessible from Ruby)
static RUST_HANDLE_IVAR: &std::ffi::CStr = c"__lkt_rust__";

/// RustNative module methods - added to CompiledProgram
struct RustNative;

impl RustNative {
    /// Load Rust native handle from Ruby data
    /// compiled_program.load_rust_native(data) -> self
    fn load_rust_native(rb_self: Value, rb_data: RHash) -> Result<Value, Error> {
        let ruby = Ruby::get().unwrap();
        let handle = RustHandle::load_from_ruby(rb_data)?;

        // Store handle as internal variable (non-@ name)
        unsafe {
            let ivar_id = rb_sys::rb_intern(RUST_HANDLE_IVAR.as_ptr());
            let handle_value: rb_sys::VALUE = std::mem::transmute::<Value, rb_sys::VALUE>(handle.into_value_with(&ruby));
            rb_sys::rb_ivar_set(std::mem::transmute::<Value, rb_sys::VALUE>(rb_self), ivar_id, handle_value);
        }

        Ok(rb_self)
    }

    /// Check if Rust native handle is loaded
    fn rust_native_loaded(rb_self: Value) -> bool {
        let handle = unsafe {
            let ivar_id = rb_sys::rb_intern(RUST_HANDLE_IVAR.as_ptr());
            rb_sys::rb_ivar_get(std::mem::transmute::<Value, rb_sys::VALUE>(rb_self), ivar_id)
        };
        handle != rb_sys::Qnil as rb_sys::VALUE
    }

    /// Tokenize using Rust VM and yield to block
    fn lex_rust_native(rb_self: Value, rb_bytes: RString) -> Result<Value, Error> {
        let handle = Self::get_handle(rb_self)?;
        handle.lex_native_block(rb_bytes)
    }

    /// Create a FastLexStream
    fn create_rust_stream(rb_self: Value, rb_bytes: RString) -> Result<Value, Error> {
        let handle = Self::get_handle(rb_self)?;
        handle.create_fast_stream(rb_bytes)
    }

    /// Get handle from internal variable
    fn get_handle(rb_self: Value) -> Result<&'static RustHandle, Error> {
        let ruby = Ruby::get().unwrap();
        let handle_value = unsafe {
            let ivar_id = rb_sys::rb_intern(RUST_HANDLE_IVAR.as_ptr());
            rb_sys::rb_ivar_get(std::mem::transmute::<Value, rb_sys::VALUE>(rb_self), ivar_id)
        };

        if handle_value == rb_sys::Qnil as rb_sys::VALUE {
            return Err(Error::new(
                ruby.exception_runtime_error(),
                "Rust native not loaded. Call load_rust_native first.",
            ));
        }

        // Convert VALUE back to RustHandle reference
        let handle: &RustHandle = unsafe {
            let value: Value = std::mem::transmute(handle_value);
            TryConvert::try_convert(value)?
        };

        Ok(handle)
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    // Define LexerKit module and IR submodule
    let lexer_kit = ruby.define_module("LexerKit")?;
    let ir = lexer_kit.define_module("IR")?;

    // Define RustHandle class (internal, not meant to be used directly)
    let rust_handle = ir.define_class("RustHandle", ruby.class_object())?;
    rust_handle
        .define_singleton_method("load_from_ruby", function!(RustHandle::load_from_ruby, 1))?;
    rust_handle.define_method("lex_native", method!(RustHandle::lex_native, 1))?;
    rust_handle.define_method("lex_native_block", method!(RustHandle::lex_native_block, 1))?;
    rust_handle.define_method(
        "create_fast_stream",
        method!(RustHandle::create_fast_stream, 1),
    )?;

    // Define RustNative module (to be included in CompiledProgram)
    let rust_native = ir.define_module("RustNative")?;
    rust_native.define_method("load_rust_native", method!(RustNative::load_rust_native, 1))?;
    rust_native.define_method(
        "rust_native_loaded?",
        method!(RustNative::rust_native_loaded, 0),
    )?;
    rust_native.define_method("lex_rust_native", method!(RustNative::lex_rust_native, 1))?;
    rust_native.define_method(
        "create_rust_stream",
        method!(RustNative::create_rust_stream, 1),
    )?;

    // Include RustNative into CompiledProgram if it exists
    let compiled_program = ir.const_get::<_, Value>("CompiledProgram");
    if let Ok(cp) = compiled_program {
        unsafe {
            rb_sys::rb_include_module(
                std::mem::transmute::<Value, rb_sys::VALUE>(cp),
                std::mem::transmute::<Value, rb_sys::VALUE>(rust_native.as_value()),
            );
        }
    }

    // Initialize FastLexStream class (rb-sys based, no RefCell overhead)
    fast_stream::init_fast_stream();

    Ok(())
}
