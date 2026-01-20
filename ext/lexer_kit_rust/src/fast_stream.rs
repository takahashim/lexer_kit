//! LexStream - High-performance streaming lexer
//!
//! This module implements LexStream directly in Rust using rb-sys,
//! avoiding Ruby wrapper overhead for maximum performance.

use crate::types::CompiledProgram;
use crate::vm;
use rb_sys::*;
use std::ptr;

const STRIDE: usize = 3;

/// Raw token buffer - no RefCell, direct pointer access
#[repr(C)]
struct FastTokenBuffer {
    /// Flat array: [token_id, start, len] * count
    data: *mut i32,
    /// Allocated capacity (number of i32 elements)
    capacity: usize,
    /// Number of tokens (data elements / 3)
    count: usize,
    /// Current position
    index: usize,
}

impl FastTokenBuffer {
    /// Create from collected tokens
    fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
        let count = tokens.len();
        let capacity = count * STRIDE;

        let data = if capacity > 0 {
            let layout = std::alloc::Layout::array::<i32>(capacity).unwrap();
            let ptr = unsafe { std::alloc::alloc(layout) as *mut i32 };
            if ptr.is_null() {
                std::alloc::handle_alloc_error(layout);
            }

            for (i, (token_id, start, length)) in tokens.into_iter().enumerate() {
                if start > i32::MAX as usize || length > i32::MAX as usize {
                    unsafe { std::alloc::dealloc(ptr as *mut u8, layout) };
                    return Err("token position exceeds maximum value (input too large)");
                }
                unsafe {
                    *ptr.add(i * STRIDE) = token_id as i32;
                    *ptr.add(i * STRIDE + 1) = start as i32;
                    *ptr.add(i * STRIDE + 2) = length as i32;
                }
            }
            ptr
        } else {
            ptr::null_mut()
        };

        Ok(Self {
            data,
            capacity,
            count,
            index: 0,
        })
    }

    #[inline(always)]
    fn eof(&self) -> bool {
        self.index >= self.count
    }

    #[inline(always)]
    fn token_id(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            unsafe { *self.data.add(self.index * STRIDE) }
        }
    }

    #[inline(always)]
    fn start(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            unsafe { *self.data.add(self.index * STRIDE + 1) }
        }
    }

    #[inline(always)]
    fn len(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            unsafe { *self.data.add(self.index * STRIDE + 2) }
        }
    }

    #[inline(always)]
    fn peek_token_id(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            unsafe { *self.data.add(i * STRIDE) }
        }
    }

    #[inline(always)]
    fn peek_start(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            unsafe { *self.data.add(i * STRIDE + 1) }
        }
    }

    #[inline(always)]
    fn peek_len(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            unsafe { *self.data.add(i * STRIDE + 2) }
        }
    }

    #[inline(always)]
    fn advance(&mut self) {
        if self.index < self.count {
            self.index += 1;
        }
    }
}

impl Drop for FastTokenBuffer {
    fn drop(&mut self) {
        if !self.data.is_null() && self.capacity > 0 {
            let layout = std::alloc::Layout::array::<i32>(self.capacity).unwrap();
            unsafe {
                std::alloc::dealloc(self.data as *mut u8, layout);
            }
        }
    }
}

// ============================================================================
// LexStream - Full-featured streaming lexer
// ============================================================================

/// LexStream holds token buffer plus metadata for token_name, error?, line_col
#[repr(C)]
pub struct LexStream {
    buffer: FastTokenBuffer,
    /// Ruby Array of token name Symbols
    token_names: VALUE,
    /// Error token ID (-1 if none)
    error_token_id: i32,
    /// Original input string (for text extraction with encoding)
    original_input: VALUE,
    /// Binary input pointer (for line_col calculation)
    input_ptr: *const u8,
    /// Input length
    input_len: usize,
    /// Compiled program reference (for make_token)
    program: VALUE,
}

// ============================================================================
// Ruby TypedData integration
// ============================================================================

static mut LEX_STREAM_CLASS: VALUE = 0;
static mut LEX_STREAM_DATA_TYPE: *const rb_data_type_t = ptr::null();

unsafe extern "C" fn lex_stream_mark(ptr: *mut libc::c_void) {
    if !ptr.is_null() {
        let stream = &*(ptr as *const LexStream);
        rb_gc_mark(stream.token_names);
        rb_gc_mark(stream.original_input);
        rb_gc_mark(stream.program);
    }
}

unsafe extern "C" fn lex_stream_free(ptr: *mut libc::c_void) {
    if !ptr.is_null() {
        let _ = Box::from_raw(ptr as *mut LexStream);
    }
}

unsafe extern "C" fn lex_stream_size(ptr: *const libc::c_void) -> size_t {
    if ptr.is_null() {
        0
    } else {
        let stream = &*(ptr as *const LexStream);
        (std::mem::size_of::<LexStream>()
            + stream.buffer.capacity * std::mem::size_of::<i32>()) as size_t
    }
}

#[inline(always)]
unsafe fn get_stream(obj: VALUE) -> *mut LexStream {
    RTYPEDDATA_GET_DATA(obj) as *mut LexStream
}

// ============================================================================
// Thread-local storage for passing program between magnus and rb-sys
// ============================================================================

thread_local! {
    static CURRENT_PROGRAM: std::cell::RefCell<*const CompiledProgram> = const { std::cell::RefCell::new(ptr::null()) };
}

pub fn set_current_program(prog: *const CompiledProgram) {
    CURRENT_PROGRAM.with(|p| {
        *p.borrow_mut() = prog;
    });
}

fn get_current_program() -> *const CompiledProgram {
    CURRENT_PROGRAM.with(|p| *p.borrow())
}

// ============================================================================
// Ruby method implementations
// ============================================================================

extern "C" {
    fn rb_str_subseq(str: VALUE, beg: libc::c_long, len: libc::c_long) -> VALUE;
}

/// LexStream.create(program, input) -> LexStream
unsafe extern "C" fn lex_stream_create(
    _klass: VALUE,
    program: VALUE,
    input: VALUE,
) -> VALUE {
    // Get the compiled program from thread-local
    let prog_ptr = get_current_program();
    if prog_ptr.is_null() {
        rb_raise(
            rb_eArgError,
            c"Program not set. Use CompiledProgram#stream".as_ptr(),
        );
    }

    // Get input bytes
    let input_ptr = rb_string_value_ptr(&input as *const _ as *mut _);
    let input_len = RSTRING_LEN(input) as usize;
    let bytes = std::slice::from_raw_parts(input_ptr as *const u8, input_len);

    // Collect tokens using VM
    let prog = &*prog_ptr;
    let tokens = match vm::collect_tokens(prog, bytes) {
        Ok(t) => t,
        Err(msg) => {
            let err_msg = std::ffi::CString::new(msg)
                .unwrap_or_else(|_| std::ffi::CString::new("VM error").unwrap());
            rb_raise(rb_eRuntimeError, err_msg.as_ptr());
            unreachable!()
        }
    };

    // Create buffer
    let buffer = match FastTokenBuffer::from_tokens(tokens) {
        Ok(b) => b,
        Err(_msg) => {
            rb_raise(rb_eRuntimeError, c"Lexer execution failed".as_ptr());
            unreachable!()
        }
    };

    // Get token_names from program
    let token_names = rb_funcall(program, rb_intern(c"token_names".as_ptr()), 0);

    // Get error_token_id from program
    let invalid_sym = rb_id2sym(rb_intern(c"INVALID".as_ptr()));
    let error_id_val = rb_funcall(program, rb_intern(c"token_id".as_ptr()), 1, invalid_sym);
    let error_token_id = if error_id_val == Qnil as VALUE {
        -1i32
    } else {
        rb_num2int(error_id_val) as i32
    };

    // Create LexStream
    let stream = Box::new(LexStream {
        buffer,
        token_names,
        error_token_id,
        original_input: input,
        input_ptr: input_ptr as *const u8,
        input_len,
        program,
    });
    let stream_ptr = Box::into_raw(stream);

    rb_data_typed_object_wrap(
        LEX_STREAM_CLASS,
        stream_ptr as *mut libc::c_void,
        LEX_STREAM_DATA_TYPE,
    )
}

/// eof? -> bool
unsafe extern "C" fn lex_stream_eof(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    if (*stream).buffer.eof() {
        Qtrue as VALUE
    } else {
        Qfalse as VALUE
    }
}

/// advance -> self
unsafe extern "C" fn lex_stream_advance(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    (*stream).buffer.advance();
    slf
}

/// token_id -> Integer or nil
unsafe extern "C" fn lex_stream_token_id(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    let id = (*stream).buffer.token_id();
    if id < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(id as isize)
    }
}

/// token_name([id]) -> Symbol or nil
unsafe extern "C" fn lex_stream_token_name(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let stream = get_stream(slf);

    let id = if argc == 0 {
        (*stream).buffer.token_id()
    } else {
        let rb_id = *argv;
        if rb_id == Qnil as VALUE {
            (*stream).buffer.token_id()
        } else {
            rb_num2int(rb_id) as i32
        }
    };

    if id < 0 {
        return Qnil as VALUE;
    }

    // Get from token_names array
    let names = (*stream).token_names;
    let len = RARRAY_LEN(names) as isize;
    if (id as isize) >= len {
        Qnil as VALUE
    } else {
        rb_ary_entry(names, id as libc::c_long)
    }
}

/// start -> Integer or nil
unsafe extern "C" fn lex_stream_start(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    if (*stream).buffer.eof() {
        return Qnil as VALUE;
    }
    let s = (*stream).buffer.start();
    if s < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(s as isize)
    }
}

/// len -> Integer or nil
unsafe extern "C" fn lex_stream_len(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    if (*stream).buffer.eof() {
        return Qnil as VALUE;
    }
    let l = (*stream).buffer.len();
    if l < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(l as isize)
    }
}

/// text -> String or nil (alias: value)
unsafe extern "C" fn lex_stream_text(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    if (*stream).buffer.eof() {
        return Qnil as VALUE;
    }
    let s = (*stream).buffer.start();
    let l = (*stream).buffer.len();
    if s < 0 || l < 0 {
        Qnil as VALUE
    } else {
        rb_str_subseq((*stream).original_input, s as libc::c_long, l as libc::c_long)
    }
}

/// error?([id]) -> bool
unsafe extern "C" fn lex_stream_error_p(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let stream = get_stream(slf);

    let id = if argc == 0 {
        (*stream).buffer.token_id()
    } else {
        let rb_id = *argv;
        if rb_id == Qnil as VALUE {
            (*stream).buffer.token_id()
        } else {
            rb_num2int(rb_id) as i32
        }
    };

    if id < 0 {
        return Qfalse as VALUE;
    }

    if id == (*stream).error_token_id {
        Qtrue as VALUE
    } else {
        Qfalse as VALUE
    }
}

/// line_col -> [Integer, Integer] or nil
unsafe extern "C" fn lex_stream_line_col(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
    let s = (*stream).buffer.start();
    if s < 0 {
        return Qnil as VALUE;
    }

    let start = s as usize;
    let input = std::slice::from_raw_parts((*stream).input_ptr, (*stream).input_len);

    // Count newlines before start position
    let mut line = 1i64;
    let mut last_newline: Option<usize> = None;
    for (i, &b) in input[..start].iter().enumerate() {
        if b == b'\n' {
            line += 1;
            last_newline = Some(i);
        }
    }

    let col = match last_newline {
        Some(pos) => (start - pos) as i64,
        None => (start + 1) as i64,
    };

    let result = rb_ary_new_capa(2);
    rb_ary_push(result, rb_int2inum(line as isize));
    rb_ary_push(result, rb_int2inum(col as isize));
    result
}

extern "C" {
    fn rb_funcallv_kw(recv: VALUE, id: ID, argc: libc::c_int, argv: *const VALUE, kw_splat: libc::c_int) -> VALUE;
}
const RB_PASS_KEYWORDS: libc::c_int = 1;

/// make_token(filename: nil) -> Token or nil
unsafe extern "C" fn lex_stream_make_token(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let stream = get_stream(slf);

    let tok_id = (*stream).buffer.token_id();
    let s = (*stream).buffer.start();
    let l = (*stream).buffer.len();

    if tok_id < 0 || s < 0 || l < 0 {
        return Qnil as VALUE;
    }

    // Parse keyword argument
    let mut opts: VALUE = Qnil as VALUE;
    rb_scan_args(argc, argv, c":".as_ptr(), &mut opts);

    let filename = if opts != Qnil as VALUE {
        let filename_id = rb_intern(c"filename".as_ptr());
        let filename_sym = rb_id2sym(filename_id);
        rb_hash_lookup2(opts, filename_sym, Qnil as VALUE)
    } else {
        Qnil as VALUE
    };

    // Build kwargs hash for make_token(tok_id, start, len, input:, filename:)
    let kwargs = rb_hash_new();
    rb_hash_aset(kwargs, rb_id2sym(rb_intern(c"input".as_ptr())), (*stream).original_input);
    if filename != Qnil as VALUE {
        rb_hash_aset(kwargs, rb_id2sym(rb_intern(c"filename".as_ptr())), filename);
    }

    // Use rb_funcallv_kw with RB_PASS_KEYWORDS to pass kwargs properly
    let args = [
        rb_int2inum(tok_id as isize),
        rb_int2inum(s as isize),
        rb_int2inum(l as isize),
        kwargs,
    ];
    rb_funcallv_kw(
        (*stream).program,
        rb_intern(c"make_token".as_ptr()),
        4,
        args.as_ptr(),
        RB_PASS_KEYWORDS,
    )
}

/// peek_token_id(n = 1) -> Integer or nil
unsafe extern "C" fn lex_stream_peek_token_id(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let n = if argc == 0 {
        1
    } else {
        let n_val = rb_num2long(*argv);
        if n_val < 0 {
            rb_raise(rb_eArgError, c"offset must be non-negative".as_ptr());
            unreachable!()
        }
        n_val as usize
    };

    let stream = get_stream(slf);
    let id = (*stream).buffer.peek_token_id(n);
    if id < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(id as isize)
    }
}

/// peek_token_name(n = 1) -> Symbol or nil
unsafe extern "C" fn lex_stream_peek_token_name(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let n = if argc == 0 {
        1
    } else {
        let n_val = rb_num2long(*argv);
        if n_val < 0 {
            rb_raise(rb_eArgError, c"offset must be non-negative".as_ptr());
            unreachable!()
        }
        n_val as usize
    };

    let stream = get_stream(slf);
    let id = (*stream).buffer.peek_token_id(n);
    if id < 0 {
        return Qnil as VALUE;
    }

    let names = (*stream).token_names;
    let len = RARRAY_LEN(names) as isize;
    if (id as isize) >= len {
        Qnil as VALUE
    } else {
        rb_ary_entry(names, id as libc::c_long)
    }
}

/// peek_start(n = 1) -> Integer or nil
unsafe extern "C" fn lex_stream_peek_start(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let n = if argc == 0 {
        1
    } else {
        let n_val = rb_num2long(*argv);
        if n_val < 0 {
            rb_raise(rb_eArgError, c"offset must be non-negative".as_ptr());
            unreachable!()
        }
        n_val as usize
    };

    let stream = get_stream(slf);
    let s = (*stream).buffer.peek_start(n);
    if s < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(s as isize)
    }
}

/// peek_len(n = 1) -> Integer or nil
unsafe extern "C" fn lex_stream_peek_len(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let n = if argc == 0 {
        1
    } else {
        let n_val = rb_num2long(*argv);
        if n_val < 0 {
            rb_raise(rb_eArgError, c"offset must be non-negative".as_ptr());
            unreachable!()
        }
        n_val as usize
    };

    let stream = get_stream(slf);
    let l = (*stream).buffer.peek_len(n);
    if l < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(l as isize)
    }
}

/// peek_text(n = 1) -> String or nil
unsafe extern "C" fn lex_stream_peek_text(argc: libc::c_int, argv: *const VALUE, slf: VALUE) -> VALUE {
    let n = if argc == 0 {
        1
    } else {
        let n_val = rb_num2long(*argv);
        if n_val < 0 {
            rb_raise(rb_eArgError, c"offset must be non-negative".as_ptr());
            unreachable!()
        }
        n_val as usize
    };

    let stream = get_stream(slf);
    let s = (*stream).buffer.peek_start(n);
    let l = (*stream).buffer.peek_len(n);
    if s < 0 || l < 0 {
        Qnil as VALUE
    } else {
        rb_str_subseq((*stream).original_input, s as libc::c_long, l as libc::c_long)
    }
}

// ============================================================================
// Initialization
// ============================================================================

pub fn init_lex_stream() {
    unsafe {
        let data_type = Box::new(rb_data_type_t {
            wrap_struct_name: c"LexerKit::LexStream".as_ptr(),
            function: rb_data_type_struct__bindgen_ty_1 {
                dmark: Some(lex_stream_mark),
                dfree: Some(lex_stream_free),
                dsize: Some(lex_stream_size),
                dcompact: None,
                reserved: [ptr::null_mut(); 1],
            },
            parent: ptr::null(),
            data: ptr::null_mut(),
            flags: 0,
        });
        LEX_STREAM_DATA_TYPE = Box::into_raw(data_type);

        let lexer_kit_id = rb_intern(c"LexerKit".as_ptr());
        let lexer_kit = if rb_const_defined(rb_cObject, lexer_kit_id) != 0 {
            rb_const_get(rb_cObject, lexer_kit_id)
        } else {
            rb_define_module(c"LexerKit".as_ptr())
        };

        LEX_STREAM_CLASS = rb_define_class_under(
            lexer_kit,
            c"LexStream".as_ptr(),
            rb_cObject,
        );

        rb_undef_alloc_func(LEX_STREAM_CLASS);

        // Class method
        rb_define_singleton_method(
            LEX_STREAM_CLASS,
            c"create".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE, VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_create)),
            2,
        );

        // Instance methods
        rb_define_method(
            LEX_STREAM_CLASS,
            c"eof?".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_eof)),
            0,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"advance".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_advance)),
            0,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"token_id".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_token_id)),
            0,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"token_name".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_token_name)),
            -1,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"start".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_start)),
            0,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"len".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_len)),
            0,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"text".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_text)),
            0,
        );

        rb_define_alias(LEX_STREAM_CLASS, c"value".as_ptr(), c"text".as_ptr());

        rb_define_method(
            LEX_STREAM_CLASS,
            c"error?".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_error_p)),
            -1,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"line_col".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_line_col)),
            0,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"make_token".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_make_token)),
            -1,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"peek_token_id".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_peek_token_id)),
            -1,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"peek_token_name".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_peek_token_name)),
            -1,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"peek_start".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_peek_start)),
            -1,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"peek_len".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_peek_len)),
            -1,
        );

        rb_define_method(
            LEX_STREAM_CLASS,
            c"peek_text".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_peek_text)),
            -1,
        );
    }
}
