//! `LexerKit::LexStream`: the tokens of one input, read in order with lookahead.
//!
//! The tokens are collected when the stream is made (`CompiledProgram#create_rust_stream`), so a
//! stream needs no program afterwards. The input String stays in the object's slot for `#input`.
//! Higher-level operations (token names, text, line and column) are `LexerKit::Runner`'s, in Ruby.

use lexer_kit_core::types::CompiledProgram;
use lexer_kit_core::TokenBuffer;
use nupur::args::index_arg;
use nupur::method;
use nupur::rb::{
    prelude::*, Builtin, DataClass, Error, IntoValue, RArray, RModule, RString, RbConst, Ruby,
    Value,
};
use nupur::typed::{Birth, Payload, Typed, TypedType};
use std::cell::RefCell;

pub(crate) struct StreamBox {
    /// Borrowed only inside one method, which runs no Ruby code meanwhile.
    buffer: RefCell<TokenBuffer>,
    /// The mode IDs of the mode stack at the end of the input, without the default mode.
    end_modes: Vec<u16>,
    /// The token ID of the scan_until the input ended inside.
    unclosed: Option<u16>,
    /// The buffer's heap bytes, fixed when it is made: what `memsize` reports, read in the GC.
    heap_bytes: usize,
}

impl Payload for StreamBox {
    fn memsize(&self) -> usize {
        std::mem::size_of::<Self>() + self.heap_bytes + self.end_modes.capacity() * 2
    }
}

/// Slot 0 is the input String.
static STREAM: TypedType<StreamBox, 1> = TypedType::base(c"LexerKit::LexStream");
static STREAM_CLASS: RbConst<DataClass> = RbConst::new();

/// A stream over the tokens `prog` finds in `input`.
pub(crate) fn create(ruby: &Ruby, prog: &CompiledProgram, input: RString) -> Result<Value, Error> {
    // The buffer keeps positions as i32. Checked on the input, not only on the tokens: tokens
    // that all start before 2 GiB would let a longer input through (docs/semantics.ja.md 9).
    if i32::try_from(input.len()).is_err() {
        return Err(Error::new(
            &crate::VM_ERROR,
            "the input of a stream must be smaller than 2 GiB",
        ));
    }
    let lexed = crate::lex(ruby, prog, input)?;
    let buffer =
        TokenBuffer::from_tokens(lexed.tokens).map_err(|e| Error::new(&crate::VM_ERROR, e))?;
    let birth = Birth {
        klass: STREAM_CLASS.defined(ruby)?,
        data: StreamBox {
            heap_bytes: buffer.heap_bytes(),
            buffer: RefCell::new(buffer),
            end_modes: lexed.end_modes,
            unclosed: lexed.unclosed,
        },
        roots: [input],
    };
    Ok(STREAM.wrap(ruby, birth)?.value())
}

fn stream(this: Value) -> Result<Typed<StreamBox, 1>, Error> {
    STREAM.check(this)
}

/// A position from the buffer, where a negative one means there is no token.
fn position(n: i32) -> Option<i32> {
    (n >= 0).then_some(n)
}

/// The optional lookahead `n` of `peek_*` (default 1).
fn lookahead(args: &[Value]) -> Result<usize, Error> {
    match args {
        [] => Ok(1),
        [n] => usize::try_from(index_arg(*n)?)
            .map_err(|_| Error::new(Builtin::ArgumentError, "offset must be non-negative")),
        _ => Err(nupur::args::arity_error(args.len(), 0, Some(1))),
    }
}

/// `#eof?`
fn eof(_: &Ruby, this: Value) -> Result<bool, Error> {
    Ok(stream(this)?.data().buffer.borrow().eof())
}

/// `#advance`: moves to the next token. Returns self.
fn advance(_: &Ruby, this: Value) -> Result<Value, Error> {
    stream(this)?.data().buffer.borrow_mut().advance();
    Ok(this)
}

/// `#token_id`: the current token's ID, or nil at the end.
fn token_id(_: &Ruby, this: Value) -> Result<Option<i32>, Error> {
    Ok(position(stream(this)?.data().buffer.borrow().token_id()))
}

/// `#start`: the current token's byte offset, or nil at the end.
fn start(_: &Ruby, this: Value) -> Result<Option<i32>, Error> {
    Ok(position(stream(this)?.data().buffer.borrow().start()))
}

/// `#len`: the current token's length in bytes, or nil at the end.
fn len(_: &Ruby, this: Value) -> Result<Option<i32>, Error> {
    Ok(position(stream(this)?.data().buffer.borrow().len()))
}

/// `#end_mode_ids`: the mode IDs of the mode stack at the end of the input, without the default
/// mode at its bottom (docs/semantics.ja.md 5).
fn end_mode_ids(ruby: &Ruby, this: Value) -> Result<RArray, Error> {
    let stream = stream(this)?;
    let modes = &stream.data().end_modes;
    let ary = nupur::build::ary(ruby, modes.len())?;
    for &mode in modes {
        nupur::build::ary_cat(ary, &[u32::from(mode).into_value(ruby)?])?;
    }
    Ok(ary)
}

/// `#unclosed_token_id`: the token ID of the scan_until the input ended inside, or nil.
fn unclosed_token_id(_: &Ruby, this: Value) -> Result<Option<u32>, Error> {
    Ok(stream(this)?.data().unclosed.map(u32::from))
}

/// `#input`: the String the stream was made from.
fn input(_: &Ruby, this: Value) -> Result<Value, Error> {
    Ok(stream(this)?.root::<0>())
}

/// `#peek_token_id(n = 1)`: the ID of the token `n` ahead, or nil past the end.
fn peek_token_id(_: &Ruby, this: Value, args: &[Value]) -> Result<Option<i32>, Error> {
    let n = lookahead(args)?;
    Ok(position(
        stream(this)?.data().buffer.borrow().peek_token_id(n),
    ))
}

/// `#peek_start(n = 1)`
fn peek_start(_: &Ruby, this: Value, args: &[Value]) -> Result<Option<i32>, Error> {
    let n = lookahead(args)?;
    Ok(position(stream(this)?.data().buffer.borrow().peek_start(n)))
}

/// `#peek_len(n = 1)`
fn peek_len(_: &Ruby, this: Value, args: &[Value]) -> Result<Option<i32>, Error> {
    let n = lookahead(args)?;
    Ok(position(stream(this)?.data().buffer.borrow().peek_len(n)))
}

pub(crate) fn init(ruby: &Ruby, lexer_kit: RModule) -> Result<(), Error> {
    let class = lexer_kit.define_data_class(ruby, "LexStream", None)?;
    STREAM_CLASS.set(class)?;
    class.define_method("eof?", method!(eof, 0))?;
    class.define_method("advance", method!(advance, 0))?;
    class.define_method("token_id", method!(token_id, 0))?;
    class.define_method("start", method!(start, 0))?;
    class.define_method("len", method!(len, 0))?;
    class.define_method("input", method!(input, 0))?;
    class.define_method("end_mode_ids", method!(end_mode_ids, 0))?;
    class.define_method("unclosed_token_id", method!(unclosed_token_id, 0))?;
    class.define_method("peek_token_id", method!(peek_token_id, -1))?;
    class.define_method("peek_start", method!(peek_start, -1))?;
    class.define_method("peek_len", method!(peek_len, -1))?;
    Ok(())
}
