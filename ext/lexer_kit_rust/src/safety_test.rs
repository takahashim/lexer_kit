//! Safety tests that can be run under Miri

#[cfg(test)]
mod tests {
    use super::super::fast_stream::FastTokenBuffer;

    #[test]
    fn test_token_buffer_basic() {
        let tokens = vec![
            (1u16, 0usize, 5usize),
            (2u16, 5usize, 3usize),
            (3u16, 8usize, 2usize),
        ];
        let mut buffer = FastTokenBuffer::from_tokens(tokens);
        
        assert!(!buffer.eof());
        assert_eq!(buffer.token_id(), 1);
        assert_eq!(buffer.start(), 0);
        assert_eq!(buffer.len(), 5);
        
        buffer.advance();
        assert_eq!(buffer.token_id(), 2);
        
        buffer.advance();
        assert_eq!(buffer.token_id(), 3);
        
        buffer.advance();
        assert!(buffer.eof());
        assert_eq!(buffer.token_id(), -1);
    }
    
    #[test]
    fn test_empty_buffer() {
        let buffer = FastTokenBuffer::from_tokens(vec![]);
        assert!(buffer.eof());
        assert_eq!(buffer.token_id(), -1);
    }
    
    #[test]
    fn test_peek() {
        let tokens = vec![
            (1u16, 0usize, 5usize),
            (2u16, 5usize, 3usize),
        ];
        let buffer = FastTokenBuffer::from_tokens(tokens);
        
        assert_eq!(buffer.peek_token_id(0), 1);
        assert_eq!(buffer.peek_token_id(1), 2);
        assert_eq!(buffer.peek_token_id(2), -1); // out of bounds
    }
}
