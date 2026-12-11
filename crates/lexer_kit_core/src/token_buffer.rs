//! Token buffer: the tokens of one input, read in order with lookahead.
//!
//! Ruby-independent: the extension's LexStream wraps it.

const STRIDE: usize = 3;

/// Token buffer using Vec for safe memory management
///
/// Memory allocation and deallocation is handled safely by Vec.
pub struct TokenBuffer {
    /// Flat array: [token_id, start, len] * count
    data: Vec<i32>,
    /// Number of tokens (data.len() / 3)
    count: usize,
    /// Current position
    index: usize,
}

// `len` is the length of the current token, not of the buffer, so `is_empty` would mislead.
#[allow(clippy::len_without_is_empty)]
impl TokenBuffer {
    /// Create from collected tokens
    pub fn from_tokens(tokens: Vec<(u16, usize, usize)>) -> Result<Self, &'static str> {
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

        Ok(Self {
            data,
            count,
            index: 0,
        })
    }

    /// Bytes this buffer holds on the heap (for the extension's memsize report).
    pub fn heap_bytes(&self) -> usize {
        self.data.capacity() * std::mem::size_of::<i32>()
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
            self.data[self.index * STRIDE]
        }
    }

    #[inline(always)]
    pub fn start(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            self.data[self.index * STRIDE + 1]
        }
    }

    #[inline(always)]
    pub fn len(&self) -> i32 {
        if self.index >= self.count {
            -1
        } else {
            self.data[self.index * STRIDE + 2]
        }
    }

    /// The index of the token `n` ahead, if there is one. Checked, so a huge `n` is past the
    /// end instead of wrapping around to an earlier token.
    #[inline(always)]
    fn peek_index(&self, n: usize) -> Option<usize> {
        self.index.checked_add(n).filter(|&i| i < self.count)
    }

    #[inline(always)]
    pub fn peek_token_id(&self, n: usize) -> i32 {
        match self.peek_index(n) {
            Some(i) => self.data[i * STRIDE],
            None => -1,
        }
    }

    #[inline(always)]
    pub fn peek_start(&self, n: usize) -> i32 {
        match self.peek_index(n) {
            Some(i) => self.data[i * STRIDE + 1],
            None => -1,
        }
    }

    #[inline(always)]
    pub fn peek_len(&self, n: usize) -> i32 {
        match self.peek_index(n) {
            Some(i) => self.data[i * STRIDE + 2],
            None => -1,
        }
    }

    #[inline(always)]
    pub fn advance(&mut self) {
        if self.index < self.count {
            self.index += 1;
        }
    }

    /// Get total number of tokens (for testing)
    #[cfg(test)]
    pub fn count(&self) -> usize {
        self.count
    }

    /// Get current index (for testing)
    #[cfg(test)]
    pub fn index(&self) -> usize {
        self.index
    }
}

// No manual Drop needed - Vec handles memory deallocation automatically
