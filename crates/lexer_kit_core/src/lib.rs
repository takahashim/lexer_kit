//! LexerKit core: the VM that runs compiled lexer programs.
//!
//! This crate does not depend on Ruby. The Ruby extension (`ext/lexer_kit_rust`)
//! is a thin layer over it, and Rust programs can use it directly.

pub mod dfa;
pub mod format;
pub mod opcodes;
pub mod position;
pub mod token_buffer;
pub mod trie;
pub mod types;
pub mod vm;

#[cfg(test)]
mod safety_test;

pub use format::{decode_program, DecodeError};
pub use position::{ColumnUnit, LineMap};
pub use token_buffer::TokenBuffer;
