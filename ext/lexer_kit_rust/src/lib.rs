//! LexerKit Rust Extension
//!
//! High-performance VM for executing compiled lexer programs.

mod fast_stream;

use lexer_kit_core::{types, vm};

use magnus::{method, prelude::*, Error, IntoValue, RArray, RString, Ruby, TryConvert, Value};
use std::cell::RefCell;
use types::CompiledProgram;

/// Wrapper for CompiledProgram to make it shareable with Ruby
#[magnus::wrap(class = "LexerKit::IR::RustHandle", free_immediately, size)]
struct RustHandle {
    prog: RefCell<CompiledProgram>,
}

impl RustHandle {
    /// Load program from its binary form (`IR::Serializer`), decoded by lexer_kit_core
    fn load_from_binary(rb_binary: RString) -> Result<Self, Error> {
        let ruby = Ruby::get().unwrap();
        // Copy first: decoding runs no Ruby code, but the copy keeps the slice's lifetime trivial.
        let bytes = unsafe { rb_binary.as_slice() }.to_vec();
        let prog = lexer_kit_core::decode_program(&bytes)
            .map_err(|e| Error::new(ruby.exception_arg_error(), e.to_string()))?;
        Ok(Self {
            prog: RefCell::new(prog),
        })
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
}

/// Internal variable name for Rust handle (non-@ name, inaccessible from Ruby)
static RUST_HANDLE_IVAR: &std::ffi::CStr = c"__lkt_rust__";

/// RustNative module methods - added to CompiledProgram
struct RustNative;

impl RustNative {
    /// Load Rust native handle from the program binary (`CompiledProgram#to_binary`)
    /// compiled_program.load_rust_native(binary) -> self
    fn load_rust_native(rb_self: Value, rb_binary: RString) -> Result<Value, Error> {
        Self::store_handle(rb_self, RustHandle::load_from_binary(rb_binary)?)
    }

    fn store_handle(rb_self: Value, handle: RustHandle) -> Result<Value, Error> {
        let ruby = Ruby::get().unwrap();

        // Store handle as internal variable (non-@ name)
        unsafe {
            let ivar_id = rb_sys::rb_intern(RUST_HANDLE_IVAR.as_ptr());
            let handle_value: rb_sys::VALUE =
                std::mem::transmute::<Value, rb_sys::VALUE>(handle.into_value_with(&ruby));
            rb_sys::rb_ivar_set(
                std::mem::transmute::<Value, rb_sys::VALUE>(rb_self),
                ivar_id,
                handle_value,
            );
        }

        Ok(rb_self)
    }

    /// Check if Rust native handle is loaded
    fn rust_native_loaded(rb_self: Value) -> bool {
        let handle = unsafe {
            let ivar_id = rb_sys::rb_intern(RUST_HANDLE_IVAR.as_ptr());
            rb_sys::rb_ivar_get(
                std::mem::transmute::<Value, rb_sys::VALUE>(rb_self),
                ivar_id,
            )
        };
        handle != rb_sys::Qnil as rb_sys::VALUE
    }

    /// Tokenize using Rust VM and yield to block
    fn lex_rust_native(rb_self: Value, rb_bytes: RString) -> Result<Value, Error> {
        let handle = Self::get_handle(rb_self)?;
        handle.lex_native_block(rb_bytes)
    }

    /// Create a LexStream
    fn create_rust_stream(rb_self: Value, rb_bytes: RString) -> Result<Value, Error> {
        use magnus::IntoValue;
        let handle = Self::get_handle(rb_self)?;
        let prog = handle.prog.borrow();
        let ruby = Ruby::get().unwrap();

        // Set current program for LexStream to use
        fast_stream::set_current_program(&*prog as *const CompiledProgram);

        // Create LexStream directly using rb-sys
        let result = unsafe {
            let klass = rb_sys::rb_const_get(
                rb_sys::rb_const_get(rb_sys::rb_cObject, rb_sys::rb_intern(c"LexerKit".as_ptr())),
                rb_sys::rb_intern(c"LexStream".as_ptr()),
            );
            let program_value: rb_sys::VALUE = std::mem::transmute(rb_self);
            let input_value: rb_sys::VALUE = std::mem::transmute(rb_bytes.into_value_with(&ruby));
            rb_sys::rb_funcall(
                klass,
                rb_sys::rb_intern(c"create".as_ptr()),
                2,
                program_value,
                input_value,
            )
        };

        Ok(unsafe { std::mem::transmute::<rb_sys::VALUE, Value>(result) })
    }

    /// Get handle from internal variable
    ///
    /// # Safety
    /// The returned reference is valid as long as `rb_self` is kept alive by Ruby's GC.
    /// Since this is called within Ruby method invocations where `rb_self` is rooted,
    /// the reference is guaranteed to be valid for the duration of the method call.
    ///
    /// Note: The lifetime is tied to magnus's TypedData wrapper, not truly 'static.
    /// Callers must not store this reference beyond the current method call.
    fn get_handle<'a>(rb_self: Value) -> Result<&'a RustHandle, Error> {
        let ruby = Ruby::get().unwrap();
        let handle_value = unsafe {
            let ivar_id = rb_sys::rb_intern(RUST_HANDLE_IVAR.as_ptr());
            rb_sys::rb_ivar_get(
                std::mem::transmute::<Value, rb_sys::VALUE>(rb_self),
                ivar_id,
            )
        };

        if handle_value == rb_sys::Qnil as rb_sys::VALUE {
            return Err(Error::new(
                ruby.exception_runtime_error(),
                "Rust native not loaded. Call load_rust_native first.",
            ));
        }

        // Convert VALUE back to RustHandle reference.
        // Safety: The handle is stored as an instance variable of rb_self.
        // Ruby's GC keeps rb_self alive during method calls, so the handle
        // is valid for the duration of the caller's use.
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
    rust_handle.define_method("lex_native", method!(RustHandle::lex_native, 1))?;
    rust_handle.define_method("lex_native_block", method!(RustHandle::lex_native_block, 1))?;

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

    // Initialize LexStream class (rb-sys based, no RefCell overhead)
    fast_stream::init_lex_stream();

    Ok(())
}
