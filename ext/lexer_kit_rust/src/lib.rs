//! LexerKit's Ruby native extension: runs compiled lexer programs on `lexer_kit_core`'s VM.
//!
//! Everything that touches Ruby goes through Nupur (vendor/nupur, a copy of the Ruby binding
//! layer at https://github.com/takahashim/nupur). Two kinds of objects are wrapped, and neither payload holds a Ruby value:
//!
//! - `LexerKit::IR::RustHandle`: a program decoded from its binary (`IR::Serializer`). A
//!   `CompiledProgram` keeps its handle in a hidden instance variable.
//! - `LexerKit::LexStream`: the tokens of one input, read in order with lookahead. It keeps the
//!   input String alive in its slot.
//!
//! The rules at the boundary:
//!
//! - The extension calls no Ruby method. It runs one block, `lowlevel_each`'s
//!   (`each_rust_native`), after the tokens are collected, so nothing is borrowed meanwhile.
//!   `tokenize` takes the tokens as one flat Array (`lex_rust_native`) and yields nothing.
//! - The VM runs no Ruby code. A long input is copied and lexed with the GVL released.
//! - A panic becomes `LexerKit::InternalError`, a child of `Exception` that `rescue => e` does
//!   not catch.

mod fast_stream;

use lexer_kit_core::types::CompiledProgram;
use lexer_kit_core::vm;
use nupur::args::string_arg;
use nupur::method;
use nupur::rb::object::{ivar_get, ivar_set};
use nupur::rb::{
    prelude::*, Builtin, DataClass, Error, ExceptionClass, HiddenId, IntoValue, RArray, RModule,
    RString, RbConst, Ruby, Value,
};
use nupur::typed::{Birth, Payload, Typed, TypedType};
use std::sync::OnceLock;

/// A program decoded from its binary.
pub(crate) struct ProgramBox {
    prog: CompiledProgram,
}

impl Payload for ProgramBox {}

static PROGRAM: TypedType<ProgramBox> = TypedType::base(c"LexerKit::IR::RustHandle");
static PROGRAM_CLASS: RbConst<DataClass> = RbConst::new();

/// `LexerKit::VMError`, defined in Ruby: the VM stopped on an error.
pub(crate) static VM_ERROR: RbConst<ExceptionClass> = RbConst::new();
/// `LexerKit::InvalidBinaryError`, defined in Ruby: the program binary did not decode.
static INVALID_BINARY: RbConst<ExceptionClass> = RbConst::new();

/// The hidden instance variable of a `CompiledProgram` that holds its `RustHandle`.
static HANDLE_IVAR: OnceLock<HiddenId> = OnceLock::new();

fn handle_ivar(ruby: &Ruby) -> Result<HiddenId, Error> {
    if let Some(id) = HANDLE_IVAR.get() {
        return Ok(*id);
    }
    let id = HiddenId::intern(ruby, c"__lkt_rust__")?;
    Ok(*HANDLE_IVAR.get_or_init(|| id))
}

/// The handle `load_rust_native` stored in `program`.
fn program_handle(ruby: &Ruby, program: Value) -> Result<Typed<ProgramBox, 0>, Error> {
    let handle = ivar_get(program, handle_ivar(ruby)?);
    if handle.is_nil() {
        return Err(Error::new(
            Builtin::RuntimeError,
            "Rust native not loaded. Call load_rust_native first.",
        ));
    }
    PROGRAM.check(handle)
}

/// Inputs at least this long are copied and lexed with the GVL released, so other Ruby threads
/// run meanwhile. A shorter input is read in place: releasing and taking back the GVL would
/// cost more than lexing it.
const GVL_RELEASE_MIN_BYTES: usize = 64 * 1024;

/// The tokens of `input` as (token ID, start, length), and the state at its end.
pub(crate) fn lex(ruby: &Ruby, prog: &CompiledProgram, input: RString) -> Result<vm::Lexed, Error> {
    let lexed = if input.len() < GVL_RELEASE_MIN_BYTES {
        input.with_bytes(|bytes| vm::lex(prog, bytes))
    } else {
        // A copy, not a loan: with the GVL released, another thread could change the String.
        let bytes = nupur::string::read_bytes(input)?;
        nupur::gvl::without_gvl(ruby, move || vm::lex(prog, &bytes))?
    };
    lexed.map_err(|e| Error::new(&VM_ERROR, e))
}

/// `CompiledProgram#load_rust_native(binary)`: decodes the program binary and keeps the result
/// in the program. Returns the program.
fn load_rust_native(ruby: &Ruby, this: Value, binary: Value) -> Result<Value, Error> {
    let binary = string_arg(binary)?;
    // A closure, not the function: nupur_lints checks what a body lent the bytes calls.
    #[allow(clippy::redundant_closure)]
    let prog = binary
        .with_bytes(|bytes| lexer_kit_core::decode_program(bytes))
        .map_err(|e| Error::new(&INVALID_BINARY, format_args!("{e}")))?;
    let birth = Birth {
        klass: PROGRAM_CLASS.defined(ruby)?,
        data: ProgramBox { prog },
        roots: [],
    };
    let handle = PROGRAM.wrap::<Value>(ruby, birth)?;
    ivar_set(this, handle_ivar(ruby)?, handle.value())?;
    Ok(this)
}

/// `CompiledProgram#rust_native_loaded?`
fn rust_native_loaded(ruby: &Ruby, this: Value) -> Result<bool, Error> {
    Ok(PROGRAM.is(ivar_get(this, handle_ivar(ruby)?)))
}

/// How many values `lex_rust_native` appends to its Array in one call.
const FLAT_CHUNK: usize = 3 * 64;

/// `CompiledProgram#lex_rust_native(bytes)`: the tokens of `bytes` as one flat Array,
/// `[token_id, start, length, token_id, start, length, ...]`.
fn lex_rust_native(ruby: &Ruby, this: Value, bytes: Value) -> Result<RArray, Error> {
    let bytes = string_arg(bytes)?;
    let handle = program_handle(ruby, this)?;
    let tokens = lex(ruby, &handle.data().prog, bytes)?.tokens;

    let flat = nupur::build::ary(ruby, tokens.len().saturating_mul(3))?;
    // On the stack, where the GC sees the values until they are in the Array.
    let mut chunk = [ruby.qnil(); FLAT_CHUNK];
    let mut filled = 0;
    for (token_id, start, length) in tokens {
        chunk[filled] = u32::from(token_id).into_value(ruby)?;
        chunk[filled + 1] = start.into_value(ruby)?;
        chunk[filled + 2] = length.into_value(ruby)?;
        filled += 3;
        if filled == FLAT_CHUNK {
            nupur::build::ary_cat(flat, &chunk)?;
            filled = 0;
        }
    }
    nupur::build::ary_cat(flat, &chunk[..filled])?;
    Ok(flat)
}

/// `CompiledProgram#each_rust_native(bytes)`: yields each token of `bytes` to the block as
/// `token_id, start, length`. Returns nil.
///
/// The tokens are collected first, so nothing is borrowed while the block runs: the block may
/// lex again, or reload the program, and its exceptions and `break` come back as `Err`.
fn each_rust_native(ruby: &Ruby, this: Value, bytes: Value) -> Result<(), Error> {
    let bytes = string_arg(bytes)?;
    let handle = program_handle(ruby, this)?;
    let tokens = lex(ruby, &handle.data().prog, bytes)?.tokens;
    drop(handle);
    for (token_id, start, length) in tokens {
        let vals = [
            u32::from(token_id).into_value(ruby)?,
            start.into_value(ruby)?,
            length.into_value(ruby)?,
        ];
        #[cfg_attr(
            dylint_lib = "nupur_lints",
            allow(
                runs_callers_ruby,
                reason = "lowlevel_each's block, called for each token"
            )
        )]
        nupur::rb::method::yield_values(ruby, vals)?;
    }
    Ok(())
}

/// `CompiledProgram#create_rust_stream(input)`: a `LexStream` over the tokens of `input`.
fn create_rust_stream(ruby: &Ruby, this: Value, input: Value) -> Result<Value, Error> {
    let input = string_arg(input)?;
    let handle = program_handle(ruby, this)?;
    fast_stream::create(ruby, &handle.data().prog, input)
}

fn check(ruby: &Ruby) -> Result<(), Error> {
    nupur::abi::check_running_api("lexer_kit_rust", "rake compile")?;
    nupur::abi::check_raise_state(ruby)?;
    // A second copy (the versioned binary and a local build) is a LoadError, not a half-run init.
    nupur::abi::check_undefined(ruby, &["LexerKit", "IR", "RustHandle"])
}

/// The exception class `LexerKit::<name>`, which lib/lexer_kit/errors.rb defines.
fn ruby_error(ruby: &Ruby, lexer_kit: RModule, name: &str) -> Result<ExceptionClass, Error> {
    #[cfg_attr(
        dylint_lib = "nupur_lints",
        allow(
            runs_callers_ruby,
            reason = "at init, a constant lib/lexer_kit/errors.rb has already defined: no autoload runs"
        )
    )]
    let class = lexer_kit.const_get(ruby, name)?;
    ExceptionClass::from_value(class).ok_or_else(|| {
        Error::new(
            Builtin::TypeError,
            format_args!("LexerKit::{name} is not an exception class"),
        )
    })
}

fn init(ruby: &Ruby) -> Result<(), Error> {
    let lexer_kit = ruby.define_module("LexerKit")?;
    let internal = lexer_kit.define_error("InternalError", ruby.exception_exception())?;
    nupur::rb::error::INTERNAL_ERROR.set(internal)?;
    VM_ERROR.set(ruby_error(ruby, lexer_kit, "VMError")?)?;
    INVALID_BINARY.set(ruby_error(ruby, lexer_kit, "InvalidBinaryError")?)?;

    let ir = lexer_kit.define_module("IR")?;
    let handle = ir.define_data_class(ruby, "RustHandle", None)?;
    PROGRAM_CLASS.set(handle)?;

    // Included into CompiledProgram, defined in Ruby (lib/lexer_kit/ir) before the extension is loaded.
    #[cfg_attr(
        dylint_lib = "nupur_lints",
        allow(
            runs_callers_ruby,
            reason = "at init, a class lib/lexer_kit/ir has already defined: no autoload runs"
        )
    )]
    let program = ir.const_get(ruby, "CompiledProgram")?;
    let program = nupur::rb::RClass::from_value(program).ok_or_else(|| {
        Error::new(
            Builtin::TypeError,
            "LexerKit::IR::CompiledProgram is not a class",
        )
    })?;
    let rust_native = ir.define_module("RustNative")?;
    rust_native.define_method("load_rust_native", method!(load_rust_native, 1))?;
    rust_native.define_method("rust_native_loaded?", method!(rust_native_loaded, 0))?;
    rust_native.define_method("lex_rust_native", method!(lex_rust_native, 1))?;
    rust_native.define_method("each_rust_native", method!(each_rust_native, 1))?;
    rust_native.define_method("create_rust_stream", method!(create_rust_stream, 1))?;
    program.include_module(rust_native)?;

    fast_stream::init(ruby, lexer_kit)?;
    Ok(())
}

#[no_mangle]
#[allow(non_snake_case)]
pub extern "C" fn Init_lexer_kit_rust() {
    // SAFETY: Ruby calls `Init_lexer_kit_rust` on its thread, with the GVL held.
    unsafe { nupur::rb::method::run_init(check, init) };
}
