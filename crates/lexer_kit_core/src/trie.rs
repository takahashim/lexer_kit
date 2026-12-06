//! Literal Trie matching
//!
//! This module implements trie-based literal matching for the lexer VM.
//! The trie format is a binary serialization format:
//!
//! Header (8 bytes):
//!   - node_count: u32 (big-endian)
//!   - edge_count: u32 (big-endian)
//!
//! Nodes (12 bytes each):
//!   - edge_start: u32 (big-endian) - index into edges array
//!   - edge_len: u16 (big-endian) - number of outgoing edges
//!   - order: u16 (big-endian) - match priority
//!   - action: u32 (big-endian) - action IP (0xFFFFFFFF = no action)
//!
//! Edges (5 bytes each):
//!   - byte: u8 - the byte to match
//!   - child_idx: u32 (big-endian) - index of child node

/// Trie match result
#[derive(Debug, Clone, Copy)]
pub struct TrieMatch {
    pub length: usize,
    pub order: u16,
    pub action_ip: u32,
}

/// Read big-endian u32 from bytes
#[inline]
fn read_u32(bytes: &[u8]) -> u32 {
    ((bytes[0] as u32) << 24)
        | ((bytes[1] as u32) << 16)
        | ((bytes[2] as u32) << 8)
        | (bytes[3] as u32)
}

/// Read big-endian u16 from bytes
#[inline]
fn read_u16(bytes: &[u8]) -> u16 {
    ((bytes[0] as u16) << 8) | (bytes[1] as u16)
}

/// Run literal trie and return best match
///
/// Returns None if no match, Some(TrieMatch) on match.
pub fn run(trie: &[u8], input: &[u8]) -> Option<TrieMatch> {
    // The header is 8 bytes; each node read below is bounds-checked
    if trie.len() < 8 {
        return None;
    }

    let node_count = read_u32(&trie[0..4]);
    let edge_count = read_u32(&trie[4..8]);

    let nodes_offset = 8;
    let nodes_size = (node_count as usize) * 12;
    let edges_offset = nodes_offset + nodes_size;
    let edges_size = (edge_count as usize) * 5;

    if edges_offset + edges_size > trie.len() {
        return None;
    }

    let mut best: Option<TrieMatch> = None;
    let mut node_idx: u32 = 0;
    let mut pos = 0;

    while pos < input.len() {
        // Read current node
        let node_ptr = nodes_offset + (node_idx as usize) * 12;
        if node_ptr + 12 > trie.len() {
            break;
        }

        let edge_start = read_u32(&trie[node_ptr..node_ptr + 4]);
        let edge_len = read_u16(&trie[node_ptr + 4..node_ptr + 6]);

        let byte = input[pos];
        let mut child_idx: Option<u32> = None;

        // Search for matching edge
        let edge_base = edges_offset + (edge_start as usize) * 5;
        for i in 0..edge_len {
            let edge_ptr = edge_base + (i as usize) * 5;
            if edge_ptr + 5 > trie.len() {
                return best;
            }
            if trie[edge_ptr] == byte {
                child_idx = Some(read_u32(&trie[edge_ptr + 1..edge_ptr + 5]));
                break;
            }
        }

        match child_idx {
            Some(idx) if idx < node_count => {
                node_idx = idx;
                pos += 1;

                // Check if this node has an action
                let child_ptr = nodes_offset + (node_idx as usize) * 12;
                let order = read_u16(&trie[child_ptr + 6..child_ptr + 8]);
                let action = read_u32(&trie[child_ptr + 8..child_ptr + 12]);

                if action != 0xFFFFFFFF {
                    // Update best if longer or same length with earlier order
                    let should_update = match &best {
                        None => true,
                        Some(b) => pos > b.length || (pos == b.length && order < b.order),
                    };
                    if should_update {
                        best = Some(TrieMatch {
                            length: pos,
                            order,
                            action_ip: action,
                        });
                    }
                }
            }
            _ => break,
        }
    }

    best
}

// Kani proof: verify trie::run is memory-safe on arbitrary (malformed) trie
// bytes. The sister of DfaTable::run's memory-safety proof; the functional
// longest-match / first-wins property stays in formal/tla/TrieRun.tla.
// Run with: cargo kani
#[cfg(kani)]
mod kani_proofs {
    use super::*;

    /// trie::run never panics or indexes out of bounds for any trie byte buffer
    /// and any input (the header, node and edge offsets are all bounds-checked),
    /// and any returned match length is within the input.
    #[kani::proof]
    #[kani::unwind(6)]
    fn run_is_memory_safe() {
        const TN: usize = 20; // symbolic trie bytes (header + one node)
        const IN: usize = 2; // symbolic input bytes

        // Whole arrays are symbolic (no init loop, so the unwind bound only has
        // to cover trie::run's own loops).
        let trie_buf: [u8; TN] = kani::any();
        let tlen: usize = kani::any();
        kani::assume(tlen <= TN);
        let trie = &trie_buf[..tlen];

        let in_buf: [u8; IN] = kani::any();
        let ilen: usize = kani::any();
        kani::assume(ilen <= IN);
        let input = &in_buf[..ilen];

        // Kani checks panic/OOB automatically; assert the match stays in bounds.
        if let Some(m) = run(trie, input) {
            assert!(m.length <= input.len());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn build_simple_trie() -> Vec<u8> {
        // Build a simple trie for "a" and "ab"
        // Node 0: root (edges to 'a' -> node 1)
        // Node 1: after 'a' (action=10, edges to 'b' -> node 2)
        // Node 2: after 'ab' (action=20)
        let mut trie = Vec::new();

        // Header: 3 nodes, 2 edges
        trie.extend_from_slice(&3u32.to_be_bytes());
        trie.extend_from_slice(&2u32.to_be_bytes());

        // Node 0: edge_start=0, edge_len=1, order=0xFFFF, action=0xFFFFFFFF
        trie.extend_from_slice(&0u32.to_be_bytes());
        trie.extend_from_slice(&1u16.to_be_bytes());
        trie.extend_from_slice(&0xFFFFu16.to_be_bytes());
        trie.extend_from_slice(&0xFFFFFFFFu32.to_be_bytes());

        // Node 1: edge_start=1, edge_len=1, order=1, action=10
        trie.extend_from_slice(&1u32.to_be_bytes());
        trie.extend_from_slice(&1u16.to_be_bytes());
        trie.extend_from_slice(&1u16.to_be_bytes());
        trie.extend_from_slice(&10u32.to_be_bytes());

        // Node 2: edge_start=0, edge_len=0, order=0, action=20
        trie.extend_from_slice(&0u32.to_be_bytes());
        trie.extend_from_slice(&0u16.to_be_bytes());
        trie.extend_from_slice(&0u16.to_be_bytes());
        trie.extend_from_slice(&20u32.to_be_bytes());

        // Edge 0: byte='a', child=1
        trie.push(b'a');
        trie.extend_from_slice(&1u32.to_be_bytes());

        // Edge 1: byte='b', child=2
        trie.push(b'b');
        trie.extend_from_slice(&2u32.to_be_bytes());

        trie
    }

    #[test]
    fn test_trie_match_single() {
        let trie = build_simple_trie();
        let result = run(&trie, b"a");
        assert!(result.is_some());
        let m = result.unwrap();
        assert_eq!(m.length, 1);
        assert_eq!(m.action_ip, 10);
    }

    #[test]
    fn test_trie_match_longer() {
        let trie = build_simple_trie();
        let result = run(&trie, b"ab");
        assert!(result.is_some());
        let m = result.unwrap();
        assert_eq!(m.length, 2);
        assert_eq!(m.action_ip, 20);
    }

    #[test]
    fn test_trie_match_prefix() {
        let trie = build_simple_trie();
        let result = run(&trie, b"abc");
        assert!(result.is_some());
        let m = result.unwrap();
        assert_eq!(m.length, 2);
        assert_eq!(m.action_ip, 20);
    }

    #[test]
    fn test_trie_no_match() {
        let trie = build_simple_trie();
        let result = run(&trie, b"xyz");
        assert!(result.is_none());
    }
}
