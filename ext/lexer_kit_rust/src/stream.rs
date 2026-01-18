//! Optimized LexStream implementation
//!
//! This module implements a C-like approach: store tokens in a flat Vec<i32>
//! and wrap it as a Ruby TypedData object to minimize Ruby object allocation.

use crate::types::CompiledProgram;
use crate::vm;

/// Flat token storage: [tok0, start0, len0, tok1, start1, len1, ...]
/// Same format as C's lkt_stream_t
pub struct TokenBuffer {
    /// Flat array: [token_id, start, len] * count
    pub data: Vec<i32>,
    /// Number of tokens (data.len() / 3)
    pub count: usize,
    /// Current position
    pub index: usize,
}

const STRIDE: usize = 3;

impl TokenBuffer {
    /// Create a new token buffer by lexing input
    pub fn new(prog: &CompiledProgram, bytes: &[u8]) -> Self {
        let tokens = vm::collect_tokens(prog, bytes);

        // Pre-allocate exact size
        let mut data = Vec::with_capacity(tokens.len() * STRIDE);

        for (token_id, start, length) in tokens {
            data.push(token_id as i32);
            data.push(start as i32);
            data.push(length as i32);
        }

        let count = data.len() / STRIDE;

        Self {
            data,
            count,
            index: 0,
        }
    }

    /// Check if at end
    #[inline]
    pub fn eof(&self) -> bool {
        self.index >= self.count
    }

    /// Get current token_id
    #[inline]
    pub fn token_id(&self) -> Option<i32> {
        if self.index >= self.count {
            None
        } else {
            Some(self.data[self.index * STRIDE])
        }
    }

    /// Get current start
    #[inline]
    pub fn start(&self) -> Option<i32> {
        if self.index >= self.count {
            None
        } else {
            Some(self.data[self.index * STRIDE + 1])
        }
    }

    /// Get current length
    #[inline]
    pub fn len(&self) -> Option<i32> {
        if self.index >= self.count {
            None
        } else {
            Some(self.data[self.index * STRIDE + 2])
        }
    }

    /// Peek ahead n tokens
    #[inline]
    pub fn peek_token_id(&self, n: usize) -> Option<i32> {
        let i = self.index + n;
        if i >= self.count {
            None
        } else {
            Some(self.data[i * STRIDE])
        }
    }

    /// Advance to next token
    #[inline]
    pub fn advance(&mut self) {
        if self.index < self.count {
            self.index += 1;
        }
    }
}
