//! Core data structures for the LexerKit Rust VM
//!
//! The tables are the in-memory forms of what `format::decode_program` reads (docs/ir-spec.md 4.7).

/// DFA special values
pub const DFA_DEAD_STATE: u16 = 0;
pub const DFA_NO_ACCEPT: u16 = 0xFFFF;

/// Maximum mode stack depth
pub const MAX_MODE_STACK: usize = 64;

/// Maximum steps per token (prevents infinite loops)
pub const MAX_STEPS_PER_TOKEN: u32 = 10_000;

/// Maximum consecutive zero-length tokens before halting
pub const MAX_ZERO_PROGRESS_TOKENS: u16 = 100;

/// VM return codes
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VmResult {
    Continue,
    Emit,
    Halt,
}

/// Emit result structure (filled by emit handlers)
#[derive(Debug, Clone, Copy, Default)]
pub struct EmitResult {
    pub token_id: u16,
    pub start: usize,
    pub length: usize,
}

/// Instruction: 4 bytes packed
#[derive(Debug, Clone, Copy)]
pub struct Instruction {
    pub opcode: u8,
    pub arg_hi: u8,
    pub arg_mid: u8,
    pub arg_lo: u8,
}

impl Instruction {
    /// Extract the 24-bit argument from the instruction
    #[inline]
    pub fn arg(&self) -> u32 {
        ((self.arg_hi as u32) << 16) | ((self.arg_mid as u32) << 8) | (self.arg_lo as u32)
    }

    /// Create instruction from bytes
    pub fn from_bytes(bytes: &[u8; 4]) -> Self {
        Self {
            opcode: bytes[0],
            arg_hi: bytes[1],
            arg_mid: bytes[2],
            arg_lo: bytes[3],
        }
    }
}

/// DFA table
#[derive(Debug, Clone)]
pub struct DfaTable {
    pub state_count: u16,
    pub class_count: u16,
    pub byte_class: Vec<u8>,     // 256 bytes
    pub transitions: Vec<u16>,   // state_count * class_count
    pub accept_tokens: Vec<u16>, // state_count entries, 0xFFFF = not accepting
}

impl DfaTable {
    /// Create a new empty DFA table
    pub fn new() -> Self {
        Self {
            state_count: 0,
            class_count: 0,
            byte_class: vec![0; 256],
            transitions: Vec::new(),
            accept_tokens: Vec::new(),
        }
    }
}

impl Default for DfaTable {
    fn default() -> Self {
        Self::new()
    }
}

/// Jump table - dense 256-entry lookup for O(1) access
#[derive(Debug, Clone)]
pub struct JumpTable {
    pub lookup: [u32; 256],  // Direct byte -> offset mapping
    pub default_offset: u32, // Offset for EOF case
}

impl JumpTable {
    pub fn new() -> Self {
        Self {
            lookup: [0; 256],
            default_offset: 0,
        }
    }
}

impl Default for JumpTable {
    fn default() -> Self {
        Self::new()
    }
}

/// Constant pool entry
#[derive(Debug, Clone)]
pub struct ConstantEntry {
    pub data: Vec<u8>,
}

/// Constant pool
#[derive(Debug, Clone, Default)]
pub struct ConstantPool {
    pub entries: Vec<ConstantEntry>,
}

impl ConstantPool {
    pub fn new() -> Self {
        Self {
            entries: Vec::new(),
        }
    }

    /// Get constant data by index
    #[inline]
    pub fn get(&self, index: usize) -> Option<&[u8]> {
        self.entries.get(index).map(|e| e.data.as_slice())
    }
}

/// Keyword table entry
#[derive(Debug, Clone)]
pub struct KeywordEntry {
    pub keyword: Vec<u8>,
    pub token_id: u16,
}

/// Keyword table
#[derive(Debug, Clone)]
pub struct KeywordTable {
    pub base_token_id: u16, // Token ID when no keyword matches
    pub entries: Vec<KeywordEntry>,
}

impl KeywordTable {
    pub fn new(base_token_id: u16) -> Self {
        Self {
            base_token_id,
            entries: Vec::new(),
        }
    }
}

/// Mode entry - only offset needed at runtime
#[derive(Debug, Clone, Copy)]
pub struct Mode {
    pub start_offset: u32,
}

/// Compiled program
#[derive(Debug, Clone)]
pub struct CompiledProgram {
    pub instructions: Vec<Instruction>,
    pub dfa_tables: Vec<DfaTable>,
    pub jump_tables: Vec<JumpTable>,
    pub keyword_tables: Vec<KeywordTable>,
    pub constant_pool: ConstantPool,
    pub modes: Vec<Mode>,
    pub default_mode_offset: u32,
}

impl CompiledProgram {
    pub fn new() -> Self {
        Self {
            instructions: Vec::new(),
            dfa_tables: Vec::new(),
            jump_tables: Vec::new(),
            keyword_tables: Vec::new(),
            constant_pool: ConstantPool::new(),
            modes: Vec::new(),
            default_mode_offset: 0,
        }
    }

    /// Find mode offset by index
    #[inline]
    pub fn find_mode_offset(&self, mode_idx: u16) -> u32 {
        let offset = if (mode_idx as usize) < self.modes.len() {
            self.modes[mode_idx as usize].start_offset
        } else {
            self.default_mode_offset
        };
        // Ensure offset is within bounds
        if (offset as usize) < self.instructions.len() {
            offset
        } else {
            0
        }
    }
}

impl Default for CompiledProgram {
    fn default() -> Self {
        Self::new()
    }
}

/// VM execution state
#[derive(Debug)]
pub struct VmState<'a> {
    pub prog: &'a CompiledProgram,
    pub bytes: &'a [u8],
    pub pos: usize,
    pub mark: usize,
    pub last_match_len: usize,
    pub last_match_order: u16,
    pub last_match_ip: u32,
    pub best_match_len: usize,
    pub best_match_order: u16,
    pub best_match_ip: u32,
    pub ip: u32, // instruction pointer
    pub mode: u16,
    pub mode_stack: [u16; MAX_MODE_STACK],
    pub mode_sp: u8,
    pub failed: bool,
    pub pending_token_id: u16,
    pub has_pending_token: bool,
    // Zero-progress detection for infinite loop prevention
    pub last_emit_pos: usize,
    pub zero_progress_count: u16,
    // Error message (set on runtime errors like stack overflow)
    pub error: Option<&'static str>,
    /// The token ID of a scan_until whose close the input ended before (SCAN_UNTIL_UNCLOSED).
    pub unclosed: Option<u16>,
}

impl<'a> VmState<'a> {
    /// Initialize VM state
    pub fn new(prog: &'a CompiledProgram, bytes: &'a [u8]) -> Self {
        let ip = if (prog.default_mode_offset as usize) < prog.instructions.len() {
            prog.default_mode_offset
        } else {
            0
        };

        Self {
            prog,
            bytes,
            pos: 0,
            mark: 0,
            last_match_len: 0,
            last_match_order: 0xFFFF,
            last_match_ip: 0,
            best_match_len: 0,
            best_match_order: 0xFFFF,
            best_match_ip: 0,
            ip,
            mode: 0,
            mode_stack: [0; MAX_MODE_STACK],
            mode_sp: 0,
            failed: false,
            pending_token_id: 0,
            has_pending_token: false,
            last_emit_pos: 0,
            zero_progress_count: 0,
            error: None,
            unclosed: None,
        }
    }

    /// The mode stack without its first element (the default mode), current mode last.
    pub fn end_modes(&self) -> Vec<u16> {
        let sp = (self.mode_sp as usize).min(self.mode_stack.len());
        if sp == 0 {
            return Vec::new();
        }
        let mut modes = self.mode_stack[1..sp].to_vec();
        modes.push(self.mode);
        modes
    }

    /// Get remaining bytes from current position
    #[inline]
    pub fn remaining_bytes(&self) -> &'a [u8] {
        &self.bytes[self.pos..]
    }

    /// Check if at end of input
    #[inline]
    pub fn is_eof(&self) -> bool {
        self.pos >= self.bytes.len()
    }

    /// Get current byte (if available)
    #[inline]
    pub fn current_byte(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }

    /// Update best match if current last_match is better (longer, or same length with earlier order)
    #[inline]
    pub fn update_best_if_better(&mut self) {
        if self.last_match_len > self.best_match_len
            || (self.last_match_len == self.best_match_len
                && self.last_match_order < self.best_match_order)
        {
            self.best_match_len = self.last_match_len;
            self.best_match_order = self.last_match_order;
            self.best_match_ip = self.last_match_ip;
        }
    }

    /// Clear best match tracking state
    #[inline]
    pub fn clear_best(&mut self) {
        self.best_match_len = 0;
        self.best_match_order = 0xFFFF;
        self.best_match_ip = 0;
    }

    /// Reset position to mark
    #[inline]
    pub fn reset_pos_to_mark(&mut self) {
        self.pos = self.mark;
    }
}
