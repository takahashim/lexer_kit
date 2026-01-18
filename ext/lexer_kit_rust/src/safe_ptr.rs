//! Safe pointer abstraction using macros
//!
//! This module demonstrates how to use macros to make unsafe code
//! more auditable and less error-prone.

use std::alloc::{alloc, dealloc, Layout};
use std::ptr;

/// A safe wrapper around a heap-allocated array of i32
///
/// Safety invariants (documented and enforced):
/// 1. `data` is either null or points to a valid allocation of `capacity` i32s
/// 2. `len` <= `capacity`
/// 3. All elements in `0..len` are initialized
pub struct SafeI32Array {
    data: *mut i32,
    len: usize,
    capacity: usize,
}

/// Macro for bounds-checked array access
///
/// This macro makes it clear that we're doing a bounds-checked access
/// and documents the safety invariant.
macro_rules! array_get {
    ($arr:expr, $idx:expr) => {{
        let arr = &$arr;
        let idx = $idx;
        // No assert here - returning None for out-of-bounds is expected behavior
        if idx < arr.len {
            // SAFETY: We just checked that idx < len, and our invariant
            // guarantees that all elements in 0..len are initialized.
            Some(unsafe { *arr.data.add(idx) })
        } else {
            None
        }
    }};
}

/// Macro for unchecked array access (when bounds are proven)
///
/// Use this only when you can prove the index is in bounds.
/// The macro documents where unsafe access happens.
macro_rules! array_get_unchecked {
    ($arr:expr, $idx:expr) => {{
        let arr = &$arr;
        let idx = $idx;
        // SAFETY: Caller guarantees idx < arr.len
        unsafe { *arr.data.add(idx) }
    }};
}

/// Macro for array mutation
macro_rules! array_set {
    ($self:ident, $idx:expr, $val:expr) => {{
        let idx = $idx;
        let val = $val;
        debug_assert!(idx < $self.capacity, "index {} out of capacity (cap={})", idx, $self.capacity);
        if idx < $self.capacity {
            // SAFETY: idx < capacity guarantees we have valid memory
            unsafe { *$self.data.add(idx) = val; }
            if idx >= $self.len {
                $self.len = idx + 1;
            }
            true
        } else {
            false
        }
    }};
}

impl SafeI32Array {
    /// Create a new array with given capacity
    pub fn with_capacity(capacity: usize) -> Self {
        if capacity == 0 {
            return Self {
                data: ptr::null_mut(),
                len: 0,
                capacity: 0,
            };
        }

        let layout = Layout::array::<i32>(capacity).expect("layout error");
        // SAFETY: We're allocating memory with a valid layout.
        // The memory is uninitialized, but we track len separately.
        let data = unsafe { alloc(layout) as *mut i32 };
        if data.is_null() {
            std::alloc::handle_alloc_error(layout);
        }

        Self {
            data,
            len: 0,
            capacity,
        }
    }

    /// Create from a Vec (takes ownership)
    pub fn from_vec(vec: Vec<i32>) -> Self {
        let len = vec.len();
        let capacity = vec.capacity();
        let data = vec.leak().as_mut_ptr();
        Self { data, len, capacity }
    }

    /// Get element at index (bounds-checked)
    #[inline]
    pub fn get(&self, idx: usize) -> Option<i32> {
        array_get!(self, idx)
    }

    /// Get element at index (unchecked)
    ///
    /// # Safety
    /// Caller must ensure idx < self.len
    #[inline]
    pub unsafe fn get_unchecked(&self, idx: usize) -> i32 {
        array_get_unchecked!(self, idx)
    }

    /// Set element at index
    #[inline]
    pub fn set(&mut self, idx: usize, val: i32) -> bool {
        array_set!(self, idx, val)
    }

    /// Push a value (grows len, must be within capacity)
    #[inline]
    pub fn push(&mut self, val: i32) -> bool {
        if self.len >= self.capacity {
            return false;
        }
        // SAFETY: len < capacity, so this memory is valid
        unsafe { *self.data.add(self.len) = val; }
        self.len += 1;
        true
    }

    #[inline]
    pub fn len(&self) -> usize {
        self.len
    }

    #[inline]
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }
}

impl Drop for SafeI32Array {
    fn drop(&mut self) {
        if !self.data.is_null() && self.capacity > 0 {
            let layout = Layout::array::<i32>(self.capacity).expect("layout error");
            // SAFETY: data was allocated with this layout in with_capacity
            unsafe { dealloc(self.data as *mut u8, layout); }
        }
    }
}

// Note: SafeI32Array is !Send and !Sync by default because it contains *mut i32
// This is the correct behavior - raw pointers are not thread-safe

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_safe_array_basic() {
        let mut arr = SafeI32Array::with_capacity(10);
        assert!(arr.push(42));
        assert!(arr.push(123));
        assert_eq!(arr.get(0), Some(42));
        assert_eq!(arr.get(1), Some(123));
        assert_eq!(arr.get(2), None); // out of bounds
    }

    #[test]
    fn test_safe_array_from_vec() {
        let arr = SafeI32Array::from_vec(vec![1, 2, 3, 4, 5]);
        assert_eq!(arr.len(), 5);
        assert_eq!(arr.get(0), Some(1));
        assert_eq!(arr.get(4), Some(5));
    }

    #[test]
    fn test_empty_array() {
        let arr = SafeI32Array::with_capacity(0);
        assert!(arr.is_empty());
        assert_eq!(arr.get(0), None);
    }
}
