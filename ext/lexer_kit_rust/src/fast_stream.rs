//! Fast LexStream using rb-sys directly
//!
//! This module bypasses magnus wrappers for hot-path methods,
//! storing tokens as a flat i32 array with direct pointer access.

use crate::types::CompiledProgram;
use crate::vm;
use rb_sys::*;
use std::ptr;

const STRIDE: usize = 3;

/// Raw token buffer - no RefCell, direct pointer access
#[repr(C)]
pub struct FastTokenBuffer {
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
    /// Returns Err if any token position exceeds i32::MAX
    pub fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
        let count = tokens.len();
        let capacity = count * STRIDE;

        // Allocate raw memory
        let data = if capacity > 0 {
            let layout = std::alloc::Layout::array::<i32>(capacity).unwrap();
            let ptr = unsafe { std::alloc::alloc(layout) as *mut i32 };
            if ptr.is_null() {
                std::alloc::handle_alloc_error(layout);
            }

            // Fill data with overflow check (like C's INT32_MAX check)
            for (i, (token_id, start, length)) in tokens.into_iter().enumerate() {
                // Check for i32 overflow (inputs > 2GB)
                if start > i32::MAX as usize || length > i32::MAX as usize {
                    // Free allocated memory before returning error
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
    pub fn eof(&self) -> bool {
        self.index >= self.count
    }

    #[inline(always)]
    pub fn token_id(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            unsafe { *self.data.add(self.index * STRIDE) }
        }
    }

    #[inline(always)]
    pub fn start(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            unsafe { *self.data.add(self.index * STRIDE + 1) }
        }
    }

    #[inline(always)]
    pub fn len(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            unsafe { *self.data.add(self.index * STRIDE + 2) }
        }
    }

    #[inline(always)]
    pub fn peek_token_id(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            unsafe { *self.data.add(i * STRIDE) }
        }
    }

    #[inline(always)]
    pub fn peek_start(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            unsafe { *self.data.add(i * STRIDE + 1) }
        }
    }

    #[inline(always)]
    pub fn peek_len(&self, n: usize) -> i32 {
        let i = self.index + n;
        if i >= self.count {
            -1
        } else {
            unsafe { *self.data.add(i * STRIDE + 2) }
        }
    }

    #[inline(always)]
    pub fn advance(&mut self) {
        if self.index < self.count {
            self.index += 1;
        }
    }

    #[inline(always)]
    pub fn count(&self) -> usize {
        self.count
    }

    #[inline(always)]
    pub fn index(&self) -> usize {
        self.index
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
// Ruby TypedData integration using rb-sys
// ============================================================================

static mut FAST_STREAM_CLASS: VALUE = 0;
static mut FAST_STREAM_DATA_TYPE: *const rb_data_type_t = ptr::null();

/// Free function for TypedData
unsafe extern "C" fn fast_stream_free(ptr: *mut libc::c_void) {
    if !ptr.is_null() {
        let _ = Box::from_raw(ptr as *mut FastTokenBuffer);
    }
}

/// Size function for TypedData
unsafe extern "C" fn fast_stream_size(ptr: *const libc::c_void) -> size_t {
    if ptr.is_null() {
        0
    } else {
        let buffer = &*(ptr as *const FastTokenBuffer);
        (std::mem::size_of::<FastTokenBuffer>() + buffer.capacity * std::mem::size_of::<i32>())
            as size_t
    }
}

/// Get the FastTokenBuffer from a Ruby VALUE
#[inline(always)]
unsafe fn get_buffer(obj: VALUE) -> *mut FastTokenBuffer {
    RTYPEDDATA_GET_DATA(obj) as *mut FastTokenBuffer
}

// ============================================================================
// Thread-local storage for passing program between magnus and rb-sys
// ============================================================================

thread_local! {
    static CURRENT_PROGRAM: std::cell::RefCell<*const CompiledProgram> = const { std::cell::RefCell::new(ptr::null()) };
}

/// Set current program (called from magnus RustHandle)
pub fn set_current_program(prog: *const CompiledProgram) {
    CURRENT_PROGRAM.with(|p| {
        *p.borrow_mut() = prog;
    });
}

/// Get current program
fn get_current_program() -> *const CompiledProgram {
    CURRENT_PROGRAM.with(|p| *p.borrow())
}

// ============================================================================
// Ruby method implementations
// ============================================================================

/// FastLexStream.create(rust_handle, input_string) -> FastLexStream
unsafe extern "C" fn fast_stream_create(_klass: VALUE, _handle: VALUE, input: VALUE) -> VALUE {
    // Get the program from thread-local (set by RustHandle.create_fast_stream)
    let prog_ptr = get_current_program();
    if prog_ptr.is_null() {
        rb_raise(
            rb_eArgError,
            c"Program not set. Use RustHandle#create_fast_stream".as_ptr(),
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
            // Raise RuntimeError like C does for stack overflow etc.
            let err_msg = std::ffi::CString::new(msg)
                .unwrap_or_else(|_| std::ffi::CString::new("VM error").unwrap());
            rb_raise(rb_eRuntimeError, err_msg.as_ptr());
            unreachable!()
        }
    };

    // Create buffer with overflow check
    let buffer = match FastTokenBuffer::from_tokens(tokens) {
        Ok(b) => Box::new(b),
        Err(_msg) => {
            // Raise RuntimeError like C does for overflow
            rb_raise(
                rb_eRuntimeError,
                c"Lexer execution failed".as_ptr(),
            );
            unreachable!()
        }
    };
    let buffer_ptr = Box::into_raw(buffer);

    // Wrap in Ruby TypedData
    rb_data_typed_object_wrap(
        FAST_STREAM_CLASS,
        buffer_ptr as *mut libc::c_void,
        FAST_STREAM_DATA_TYPE,
    )
}

/// eof? -> bool
unsafe extern "C" fn fast_stream_eof(slf: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    if (*buffer).eof() {
        Qtrue as VALUE
    } else {
        Qfalse as VALUE
    }
}

/// token_id -> Integer or nil
unsafe extern "C" fn fast_stream_token_id(slf: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    let id = (*buffer).token_id();
    if id < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(id as isize)
    }
}

/// start -> Integer or nil
unsafe extern "C" fn fast_stream_start(slf: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    let s = (*buffer).start();
    if s < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(s as isize)
    }
}

/// len -> Integer or nil
unsafe extern "C" fn fast_stream_len(slf: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    let l = (*buffer).len();
    if l < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(l as isize)
    }
}

/// peek_token_id(n) -> Integer or nil
unsafe extern "C" fn fast_stream_peek_token_id(slf: VALUE, n: VALUE) -> VALUE {
    let n_val = rb_num2long(n);
    // Safety: reject negative offsets to prevent underflow (like C does)
    if n_val < 0 {
        rb_raise(
            rb_eArgError,
            c"offset must be non-negative".as_ptr(),
        );
        unreachable!()
    }
    let buffer = get_buffer(slf);
    let id = (*buffer).peek_token_id(n_val as usize);
    if id < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(id as isize)
    }
}

/// peek_start(n) -> Integer or nil
unsafe extern "C" fn fast_stream_peek_start(slf: VALUE, n: VALUE) -> VALUE {
    let n_val = rb_num2long(n);
    // Safety: reject negative offsets to prevent underflow (like C does)
    if n_val < 0 {
        rb_raise(
            rb_eArgError,
            c"offset must be non-negative".as_ptr(),
        );
        unreachable!()
    }
    let buffer = get_buffer(slf);
    let s = (*buffer).peek_start(n_val as usize);
    if s < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(s as isize)
    }
}

/// peek_len(n) -> Integer or nil
unsafe extern "C" fn fast_stream_peek_len(slf: VALUE, n: VALUE) -> VALUE {
    let n_val = rb_num2long(n);
    // Safety: reject negative offsets to prevent underflow (like C does)
    if n_val < 0 {
        rb_raise(
            rb_eArgError,
            c"offset must be non-negative".as_ptr(),
        );
        unreachable!()
    }
    let buffer = get_buffer(slf);
    let l = (*buffer).peek_len(n_val as usize);
    if l < 0 {
        Qnil as VALUE
    } else {
        rb_int2inum(l as isize)
    }
}

// Use rb_str_subseq to preserve encoding coderange from original string
extern "C" {
    fn rb_str_subseq(str: VALUE, beg: libc::c_long, len: libc::c_long) -> VALUE;
}

/// text_from(input) -> String or nil
unsafe extern "C" fn fast_stream_text_from(slf: VALUE, input: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    let s = (*buffer).start();
    let l = (*buffer).len();
    if s < 0 || l < 0 {
        Qnil as VALUE
    } else {
        rb_str_subseq(input, s as libc::c_long, l as libc::c_long)
    }
}

/// peek_text_from(input, n) -> String or nil
unsafe extern "C" fn fast_stream_peek_text_from(slf: VALUE, input: VALUE, n: VALUE) -> VALUE {
    let n_val = rb_num2long(n);
    // Safety: reject negative offsets to prevent underflow (like C does)
    if n_val < 0 {
        rb_raise(
            rb_eArgError,
            c"offset must be non-negative".as_ptr(),
        );
        unreachable!()
    }
    let buffer = get_buffer(slf);
    let s = (*buffer).peek_start(n_val as usize);
    let l = (*buffer).peek_len(n_val as usize);
    if s < 0 || l < 0 {
        Qnil as VALUE
    } else {
        rb_str_subseq(input, s as libc::c_long, l as libc::c_long)
    }
}

/// advance -> nil
unsafe extern "C" fn fast_stream_advance(slf: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    (*buffer).advance();
    Qnil as VALUE
}

/// count -> Integer
unsafe extern "C" fn fast_stream_count(slf: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    rb_int2inum((*buffer).count() as isize)
}

/// index -> Integer
unsafe extern "C" fn fast_stream_index(slf: VALUE) -> VALUE {
    let buffer = get_buffer(slf);
    rb_int2inum((*buffer).index() as isize)
}

// ============================================================================
// Initialization
// ============================================================================

/// Initialize the FastLexStream class
/// Call this from the magnus init function
pub fn init_fast_stream() {
    unsafe {
        // Create data type on heap to ensure it has a stable address
        let data_type = Box::new(rb_data_type_t {
            wrap_struct_name: c"FastLexStream".as_ptr(),
            function: rb_data_type_struct__bindgen_ty_1 {
                dmark: None,
                dfree: Some(fast_stream_free),
                dsize: Some(fast_stream_size),
                dcompact: None,
                reserved: [ptr::null_mut(); 1],
            },
            parent: ptr::null(),
            data: ptr::null_mut(),
            flags: 0,
        });
        FAST_STREAM_DATA_TYPE = Box::into_raw(data_type);

        // Get the LexerKit module - it should be defined by magnus earlier in init()
        // rb_const_get will raise NameError if not found, so we use rb_const_defined first
        let lexer_kit_id = rb_intern(c"LexerKit".as_ptr());
        let lexer_kit = if rb_const_defined(rb_cObject, lexer_kit_id) != 0 {
            rb_const_get(rb_cObject, lexer_kit_id)
        } else {
            // Fallback: define it ourselves if not found
            rb_define_module(c"LexerKit".as_ptr())
        };

        FAST_STREAM_CLASS = rb_define_class_under(
            lexer_kit,
            c"FastLexStream".as_ptr(),
            rb_cObject,
        );

        // Prevent direct allocation
        rb_undef_alloc_func(FAST_STREAM_CLASS);

        // Define class method for creation
        rb_define_singleton_method(
            FAST_STREAM_CLASS,
            c"create".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE, VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_create)),
            2,
        );

        // Define instance methods
        rb_define_method(
            FAST_STREAM_CLASS,
            c"eof?".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_eof)),
            0,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"token_id".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_token_id)),
            0,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"start".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_start)),
            0,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"len".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_len)),
            0,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"peek_token_id".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_peek_token_id)),
            1,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"peek_start".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_peek_start)),
            1,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"peek_len".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_peek_len)),
            1,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"text_from".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_text_from)),
            1,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"peek_text_from".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE, VALUE, VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_peek_text_from)),
            2,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"advance".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_advance)),
            0,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"count".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_count)),
            0,
        );

        rb_define_method(
            FAST_STREAM_CLASS,
            c"index".as_ptr(),
            Some(std::mem::transmute::<
                unsafe extern "C" fn(VALUE) -> VALUE,
                unsafe extern "C" fn() -> VALUE,
            >(fast_stream_index)),
            0,
        );
    }
}
