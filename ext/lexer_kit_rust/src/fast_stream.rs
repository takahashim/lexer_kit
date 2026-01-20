//! LexStream - High-performance streaming lexer
//!
//! This module implements the performance-critical parts of LexStream in Rust.
//! Higher-level operations like token_name, text, and line_col are implemented in Ruby.

use crate::types::CompiledProgram;
use crate::vm;
use rb_sys::*;
use std::ptr;

const STRIDE: usize = 3;

/// Token buffer using Vec for safe memory management
///
/// Memory allocation and deallocation is handled safely by Vec.
pub(crate) struct FastTokenBuffer {
    /// Flat array: [token_id, start, len] * count
    data: Vec<i32>,
    /// Number of tokens (data.len() / 3)
    count: usize,
    /// Current position
    index: usize,
}

impl FastTokenBuffer {
    /// Create from collected tokens
    pub(crate) fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
        let count = tokens.len();
        let mut data = Vec::with_capacity(count * STRIDE);

        for (token_id, start, length) in tokens {
            if start > i32::MAX as usize || length > i32::MAX as usize {
                return Err("token position exceeds maximum value (input too large)");
            }
            data.push(token_id as i32);
            data.push(start as i32);
            data.push(length as i32);
        }

        Ok(Self { data, count, index: 0 })
    }

    #[inline(always)]
    pub(crate) fn eof(&self) -> bool {
        self.index >= self.count
    }

    #[inline(always)]
    pub(crate) fn token_id(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            self.data[self.index * STRIDE]
        }
    }

    #[inline(always)]
    pub(crate) fn start(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            self.data[self.index * STRIDE + 1]
        }
    }

    #[inline(always)]
    pub(crate) fn len(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            self.data[self.index * STRIDE + 2]
        }
    }

    #[inline(always)]
    pub(crate) fn peek_token_id(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            self.data[i * STRIDE]
        }
    }

    #[inline(always)]
    pub(crate) fn peek_start(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            self.data[i * STRIDE + 1]
        }
    }

    #[inline(always)]
    pub(crate) fn peek_len(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            self.data[i * STRIDE + 2]
        }
    }

    #[inline(always)]
    pub(crate) fn advance(&mut self) {
        if self.index < self.count {
            self.index += 1;
        }
    }

    /// Get total number of tokens (for testing)
    #[inline(always)]
    pub(crate) fn count(&self) -> usize {
        self.count
    }

    /// Get current index (for testing)
    #[inline(always)]
    pub(crate) fn index(&self) -> usize {
        self.index
    }
}

// No manual Drop needed - Vec handles memory deallocation automatically

// ============================================================================
// LexStream - Minimal Rust structure for fast VM execution
// ============================================================================

/// LexStream holds token buffer. Higher-level state is managed in Ruby.
#[repr(C)]
pub struct LexStream {
    buffer: FastTokenBuffer,
}

// ============================================================================
// Ruby TypedData integration
// ============================================================================

static mut LEX_STREAM_CLASS: VALUE = 0;
static mut LEX_STREAM_DATA_TYPE: *const rb_data_type_t = ptr::null();

// No mark function needed - LexStream no longer holds Ruby VALUEs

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
            + stream.buffer.data.capacity() * std::mem::size_of::<i32>()) as size_t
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

fn take_current_program() -> *const CompiledProgram {
    CURRENT_PROGRAM.with(|p| {
        let ptr = *p.borrow();
        *p.borrow_mut() = ptr::null(); // Clear after taking
        ptr
    })
}

// ============================================================================
// Ruby method implementations
// ============================================================================

/// LexStream.create(program, input) -> LexStream
///
/// SAFETY: This method requires CURRENT_PROGRAM to be set via set_current_program()
/// before calling. It is intended to be called only from CompiledProgram#stream.
/// Direct calls will fail with an error.
unsafe extern "C" fn lex_stream_create(
    _klass: VALUE,
    program: VALUE,
    input: VALUE,
) -> VALUE {
    // Take the compiled program from thread-local (clears it to prevent reuse)
    let prog_ptr = take_current_program();
    if prog_ptr.is_null() {
        rb_raise(
            rb_eArgError,
            c"LexStream.create must be called via CompiledProgram#stream".as_ptr(),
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

    // Create LexStream (minimal Rust struct)
    let stream = Box::new(LexStream { buffer });
    let stream_ptr = Box::into_raw(stream);

    let obj = rb_data_typed_object_wrap(
        LEX_STREAM_CLASS,
        stream_ptr as *mut libc::c_void,
        LEX_STREAM_DATA_TYPE,
    );

    // Get token_names from program
    let token_names = rb_funcall(program, rb_intern(c"token_names".as_ptr()), 0);

    // Get error_token_id from program
    let invalid_sym = rb_id2sym(rb_intern(c"INVALID".as_ptr()));
    let error_id_val = rb_funcall(program, rb_intern(c"token_id".as_ptr()), 1, invalid_sym);
    let error_token_id = if error_id_val == Qnil as VALUE {
        rb_int2inum(-1)
    } else {
        error_id_val
    };

    // Set instance variables directly (avoids rb_funcall overhead)
    rb_ivar_set(obj, rb_intern(c"@input".as_ptr()), input);
    rb_ivar_set(obj, rb_intern(c"@token_names".as_ptr()), token_names);
    rb_ivar_set(obj, rb_intern(c"@error_token_id".as_ptr()), error_token_id);
    rb_ivar_set(obj, rb_intern(c"@program".as_ptr()), program);

    obj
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

/// start -> Integer or nil
unsafe extern "C" fn lex_stream_start(slf: VALUE) -> VALUE {
    let stream = get_stream(slf);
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
    let l = (*stream).buffer.len();
    if l < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(l as isize)
    }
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

// ============================================================================
// Initialization
// ============================================================================

pub fn init_lex_stream() {
    unsafe {
        let data_type = Box::new(rb_data_type_t {
            wrap_struct_name: c"LexerKit::LexStream".as_ptr(),
            function: rb_data_type_struct__bindgen_ty_1 {
                dmark: None, // No Ruby VALUEs to mark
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

        // Instance methods (performance-critical, kept in Rust)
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
            c"peek_token_id".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(libc::c_int, *const VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(lex_stream_peek_token_id)),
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

        // Note: token_name, text, error?, line_col, make_token, peek_token_name, peek_text
        // are implemented in Ruby (lib/lexer_kit/lex_stream.rb)
    }
}
