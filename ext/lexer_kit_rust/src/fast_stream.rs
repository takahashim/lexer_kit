//! `LexerKit::LexStream`: the tokens of one input, read in order with lookahead.
//!
//! The tokens are collected when the stream is made (`CompiledProgram#create_rust_stream`), so a
//! stream needs no program afterwards. The input String stays in the object's slot for `#input`.
//! Higher-level operations (token names, text) are `LexerKit::Runner`'s, in Ruby. Line and column
//! are computed here (`line_col`, `line_col_at`), from `lexer_kit_core::LineMap`.

use lexer_kit_core::types::CompiledProgram;
use lexer_kit_core::{ColumnUnit, LineMap, TokenBuffer};
use nupur::args::{index_arg, integer_arg, string_arg};
use nupur::method;
use nupur::rb::{
    prelude::*, Builtin, DataClass, Error, IntoValue, RArray, RModule, RString, RbConst, Ruby,
    Value,
};
use nupur::typed::{Birth, External, Payload, Typed, TypedType};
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
    /// The line starts of the input, made by the first `line_col` or `line_col_at`. Borrowed
    /// only inside one method, as `buffer`.
    lines: RefCell<Option<LineMap>>,
    /// The heap bytes of the buffer, `end_modes` and the line map, reported to the GC: memory
    /// Ruby does not allocate, which would otherwise never count towards a collection.
    external: External,
}

impl StreamBox {
    /// The bytes held outside Ruby's heap, with `lines` bytes of line map.
    fn outside(&self, lines: usize) -> usize {
        self.heap_bytes + self.end_modes.capacity() * 2 + lines
    }
}

impl Payload for StreamBox {
    fn memsize(&self) -> usize {
        let lines = self
            .lines
            .try_borrow()
            .map_or(0, |m| m.as_ref().map_or(0, LineMap::heap_bytes));
        std::mem::size_of::<Self>() + self.outside(lines)
    }

    fn reported_external(&self) -> usize {
        self.external.reported()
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
            lines: RefCell::new(None),
            external: External::new(),
        },
        roots: [input],
    };
    let stream = STREAM.wrap(ruby, birth)?;
    // Once the object owns the payload, so that its free gives the report back.
    let data = stream.data();
    data.external.report(ruby, data.outside(0));
    Ok(stream.value())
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

/// The column unit of `line_col` and `line_col_at`: 0 counts bytes, 1 characters.
fn column_unit(unit: Value) -> Result<ColumnUnit, Error> {
    match index_arg(unit)? {
        0 => Ok(ColumnUnit::Byte),
        1 => Ok(ColumnUnit::Char),
        _ => Err(Error::new(
            Builtin::ArgumentError,
            "column unit must be 0 or 1",
        )),
    }
}

/// The (line, column) of `offset` in the stream's input, as a two-element Array.
fn locate(ruby: &Ruby, this: Value, offset: usize, unit: ColumnUnit) -> Result<RArray, Error> {
    let stream = stream(this)?;
    // The input is frozen (`CompiledProgram#stream`), so its bytes are those the tokens came from.
    let input = string_arg(stream.root::<0>())?;
    let (line, column, heap) = {
        let mut lines = stream.data().lines.borrow_mut();
        // A plain `&mut` into the cell, which the closure that reads the bytes may take.
        let lines: &mut Option<LineMap> = &mut lines;
        input.with_bytes(|bytes| {
            let map = lines.get_or_insert_with(|| LineMap::new(bytes));
            let (line, column) = map.line_col(bytes, offset, unit);
            (line, column, map.heap_bytes())
        })
    };
    // After the borrow: a report may run a collection, which reads `memsize`. A no-op once the
    // map's size has been reported.
    let data = stream.data();
    data.external.report(ruby, data.outside(heap));
    nupur::build::ary_from(ruby, &[line.into_value(ruby)?, column.into_value(ruby)?])
}

/// `#line_col(unit)`: the line and column of the current token's start, or nil at the end.
fn line_col(ruby: &Ruby, this: Value, unit: Value) -> Result<Option<RArray>, Error> {
    let unit = column_unit(unit)?;
    // A negative start means there is no token (`position`).
    let Ok(start) = usize::try_from(stream(this)?.data().buffer.borrow().start()) else {
        return Ok(None);
    };
    locate(ruby, this, start, unit).map(Some)
}

/// `#line_col_at(offset, unit)`: the line and column of the byte offset `offset`, which is
/// from 0 to the length of the input.
fn line_col_at(ruby: &Ruby, this: Value, offset: Value, unit: Value) -> Result<RArray, Error> {
    let unit = column_unit(unit)?;
    // A negative offset or a Bignum is outside the input as well: an IndexError, not the
    // RangeError of index_arg. to_usize_within tells these apart without making a RangeError.
    let offset = integer_arg(offset)?;
    let len = string_arg(stream(this)?.root::<0>())?.len();
    match offset.to_usize_within()? {
        Some(o) if o <= len => locate(ruby, this, o, unit),
        _ => {
            let digits = offset
                .to_decimal(ruby)?
                .with_bytes(|b| String::from_utf8_lossy(b).into_owned());
            Err(Error::new(
                Builtin::IndexError,
                format_args!("offset {digits} is outside the input (0..{len})"),
            ))
        }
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
    class.define_method("line_col", method!(line_col, 1))?;
    class.define_method("line_col_at", method!(line_col_at, 2))?;
    Ok(())
}
