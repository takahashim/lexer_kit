//! DFA (Deterministic Finite Automaton) execution
//!
//! This module implements DFA-based pattern matching for the lexer VM.

use crate::types::{DfaTable, DFA_DEAD_STATE, DFA_NO_ACCEPT};

/// DFA match result (length of the match)
#[derive(Debug, Clone, Copy)]
pub struct DfaMatch {
    pub length: usize,
}

impl DfaTable {
    /// Run DFA on input bytes, returning the length of the longest match.
    ///
    /// Returns None if no state accepts. The accept token value only marks a state as accepting.
    /// Supports zero-length matches (e.g., "a*" matching empty string).
    pub fn run(&self, bytes: &[u8]) -> Option<DfaMatch> {
        // Safety check: verify DFA has valid dimensions
        if self.state_count == 0 || self.class_count == 0 {
            return None;
        }
        if self.byte_class.len() < 256 {
            return None;
        }
        if self.transitions.is_empty() || self.accept_tokens.is_empty() {
            return None;
        }

        let mut state: u16 = 1; // Start state (0 is dead state)
        let mut last_accept: Option<DfaMatch> = None;

        // Validate start state is within bounds
        if state >= self.state_count {
            return None;
        }

        // A table built by hand may list fewer accept entries than states: a missing one does not
        // accept.
        let accepts = |state: u16| {
            self.accept_tokens
                .get(state as usize)
                .is_some_and(|&token| token != DFA_NO_ACCEPT)
        };

        // Check if start state is accepting (handles zero-length matches like "a*")
        if accepts(state) {
            last_accept = Some(DfaMatch { length: 0 });
        }

        for (i, &byte) in bytes.iter().enumerate() {
            let cls = self.byte_class[byte as usize];
            // A class at or past class_count would read the next state's row.
            if u16::from(cls) >= self.class_count {
                break;
            }
            let idx = (state as usize) * (self.class_count as usize) + (cls as usize);

            if idx >= self.transitions.len() {
                break;
            }

            state = self.transitions[idx];

            if state == DFA_DEAD_STATE || state >= self.state_count {
                break;
            }

            // Check if accepting state
            if accepts(state) {
                last_accept = Some(DfaMatch { length: i + 1 });
            }
        }

        last_accept
    }
}

/// Scan until delimiter found (using memchr for optimization)
///
/// Returns the position where delimiter starts, or input length if not found.
pub fn scan_until(bytes: &[u8], delim: &[u8]) -> usize {
    if delim.is_empty() {
        return bytes.len();
    }

    if delim.len() == 1 {
        // Single-byte delimiter: use memchr for SIMD optimization
        return memchr_single(bytes, delim[0]).unwrap_or(bytes.len());
    }

    // Multi-byte delimiter: search for first byte, then check rest
    let first = delim[0];
    let mut pos = 0;

    while pos < bytes.len() {
        match memchr_single(&bytes[pos..], first) {
            Some(idx) => {
                let abs_idx = pos + idx;
                if abs_idx + delim.len() > bytes.len() {
                    return bytes.len();
                }
                if &bytes[abs_idx..abs_idx + delim.len()] == delim {
                    return abs_idx;
                }
                pos = abs_idx + 1;
            }
            None => return bytes.len(),
        }
    }

    bytes.len()
}

/// Simple memchr implementation
#[inline]
fn memchr_single(haystack: &[u8], needle: u8) -> Option<usize> {
    haystack.iter().position(|&b| b == needle)
}

/// Match literal string at current position
///
/// Returns true if the bytes at the start match the literal.
#[inline]
pub fn match_literal(bytes: &[u8], literal: &[u8]) -> bool {
    if bytes.len() < literal.len() {
        return false;
    }
    &bytes[..literal.len()] == literal
}

/// Scan until delimiter found, skipping escape sequences
///
/// Returns (found, position) where found is true if delimiter was found.
pub fn scan_until_escape(bytes: &[u8], close: &[u8], escape: &[u8]) -> (bool, usize) {
    let mut pos = 0;

    while pos < bytes.len() {
        let remaining = &bytes[pos..];
        let scanned = scan_until(remaining, close);

        if scanned >= remaining.len() {
            // Delimiter not found - reached EOF
            return (false, bytes.len());
        }

        let hit = pos + scanned;

        // Check if this delimiter is part of an escape sequence
        if !escape.is_empty() {
            // Case 1: escape sequence starts with the close delimiter
            // e.g., escape = "{[{]}" with close = "{["
            if escape.starts_with(close)
                && hit + escape.len() <= bytes.len()
                && &bytes[hit..hit + escape.len()] == escape
            {
                // Escape sequence found - skip past it and continue
                pos = hit + escape.len();
                continue;
            }

            // Case 2: escape sequence ends with the close delimiter
            // e.g., escape = "\\\"" with close = "\""
            if escape.len() > close.len() && escape.ends_with(close) {
                let prefix_len = escape.len() - close.len();
                if hit >= prefix_len && &bytes[hit - prefix_len..hit + close.len()] == escape {
                    // Escape sequence found - skip past the close delimiter
                    pos = hit + close.len();
                    continue;
                }
            }
        }

        // Delimiter found without escape
        return (true, hit);
    }

    (false, bytes.len())
}

#[cfg(any(test, kani))]
/// The delimiter search of docs/semantics.ja.md 4.4, `scan(c, e, 0, 0)`, written as it is
/// there: the first close at or after `p`; if an escape starting with the close is at it,
/// search again after the escape; if an escape ending with the close ends at it, search
/// again after the close. Mirrors `Scan` in formal/tla/ScanUntil.tla.
pub(crate) fn scan_ref(bytes: &[u8], close: &[u8], escape: &[u8]) -> (bool, usize) {
    let at = |i: usize, d: &[u8]| i + d.len() <= bytes.len() && &bytes[i..i + d.len()] == d;
    let mut p = 0;
    loop {
        let Some(h) = (p..bytes.len()).find(|&h| at(h, close)) else {
            return (false, bytes.len());
        };
        let q = escape.len().saturating_sub(close.len());
        if !escape.is_empty() && escape.starts_with(close) && at(h, escape) {
            p = h + escape.len();
        } else if !escape.is_empty() && escape.ends_with(close) && h >= q && at(h - q, escape) {
            p = h + close.len();
        } else {
            return (true, h);
        }
    }
}

// Kani proof harnesses: verify scan_until and scan_until_escape against references over all
// bounded inputs (symbolic). Complements the bounded TLC model in
// formal/tla/ScanUntil.tla by checking the real Rust code, not an abstraction.
// Run with: cargo kani
#[cfg(kani)]
mod kani_proofs {
    use super::*;

    /// Obviously-correct reference: position of the first occurrence of `delim`
    /// in `bytes`, or `bytes.len()` if not found (matching scan_until's contract).
    fn first_match_ref(bytes: &[u8], delim: &[u8]) -> usize {
        if delim.is_empty() {
            return bytes.len();
        }
        let mut i = 0;
        while i + delim.len() <= bytes.len() {
            if &bytes[i..i + delim.len()] == delim {
                return i;
            }
            i += 1;
        }
        bytes.len()
    }

    // Symbolic haystack of length 0..=N over a small alphabet {0,1}.
    // The alphabet only needs 2 symbols to form matches and partial matches;
    // keeping it small makes the proof tractable.
    const N: usize = 6;

    fn symbolic_haystack(buf: &mut [u8; N]) -> usize {
        for b in buf.iter_mut() {
            *b = kani::any();
            kani::assume(*b <= 1);
        }
        let len: usize = kani::any();
        kani::assume(len <= N);
        len
    }

    /// scan_until with a single-byte delimiter (memchr path) equals the reference.
    #[kani::proof]
    #[kani::unwind(8)]
    fn scan_until_single_byte_matches_reference() {
        let mut buf = [0u8; N];
        let len = symbolic_haystack(&mut buf);
        let hay = &buf[..len];

        let d0: u8 = kani::any();
        kani::assume(d0 <= 1);
        let delim = [d0];

        assert_eq!(scan_until(hay, &delim), first_match_ref(hay, &delim));
    }

    /// scan_until with a two-byte delimiter (partial-match / advance-by-1 path)
    /// equals the reference. This exercises the bug-prone multi-byte logic.
    #[kani::proof]
    #[kani::unwind(8)]
    fn scan_until_multi_byte_matches_reference() {
        let mut buf = [0u8; N];
        let len = symbolic_haystack(&mut buf);
        let hay = &buf[..len];

        let d0: u8 = kani::any();
        let d1: u8 = kani::any();
        kani::assume(d0 <= 1 && d1 <= 1);
        let delim = [d0, d1];

        assert_eq!(scan_until(hay, &delim), first_match_ref(hay, &delim));
    }

    /// scan_until_escape with an escape that ends with the close equals 4.4's scan, with a
    /// one-byte close (`"` / `\"`) and with overlapping two-byte closes (`00` / `100`), where
    /// "the first close not preceded by the escape" would differ.
    #[kani::proof]
    #[kani::unwind(8)]
    fn scan_until_escape_ending_with_close_matches_reference() {
        let mut buf = [0u8; N];
        for b in buf.iter_mut() {
            *b = kani::any();
            kani::assume(*b <= 2);
        }
        let len: usize = kani::any();
        kani::assume(len <= N);
        let hay = &buf[..len];

        let (close, escape): (&[u8], &[u8]) = if kani::any() {
            (&[0], &[1, 0])
        } else {
            (&[0, 0], &[1, 0, 0])
        };
        assert_eq!(
            scan_until_escape(hay, close, escape),
            scan_ref(hay, close, escape)
        );
    }

    /// scan_until_escape with an escape that starts with the close equals 4.4's scan: a
    /// multi-byte close (`01` / `012`), and escapes that both start and end with the close
    /// (`0` / `00`, as `'` / `''`; and overlapping `00` / `000`).
    #[kani::proof]
    #[kani::unwind(7)]
    fn scan_until_escape_starting_with_close_matches_reference() {
        // A multi-byte close nests scan_until's inner loop inside scan_until_escape's loop; use a
        // smaller bound to stay tractable.
        const M: usize = 5;
        let mut buf = [0u8; M];
        for b in buf.iter_mut() {
            *b = kani::any();
            kani::assume(*b <= 2);
        }
        let len: usize = kani::any();
        kani::assume(len <= M);
        let hay = &buf[..len];

        let pick: u8 = kani::any();
        let (close, escape): (&[u8], &[u8]) = match pick {
            0 => (&[0, 1], &[0, 1, 2]),
            1 => (&[0], &[0, 0]),
            _ => (&[0, 0], &[0, 0, 0]),
        };
        assert_eq!(
            scan_until_escape(hay, close, escape),
            scan_ref(hay, close, escape)
        );
    }

    /// DfaTable::run is memory-safe on an arbitrary (possibly malformed) DFA
    /// table: with symbolic transitions, accept tokens and byte classes, and a
    /// symbolic input, run() never panics or indexes out of bounds, and any
    /// returned match length is within the input. This is the Kani-specific
    /// value (safety on malformed serialized data); the functional longest-match
    /// property is verified abstractly in formal/tla/DfaRun.tla.
    #[kani::proof]
    #[kani::unwind(7)]
    fn dfa_run_is_memory_safe() {
        const STATES: u16 = 3;
        const CLASSES: u16 = 2;
        const MAXIN: usize = 4;

        let mut dfa = DfaTable::new(); // byte_class starts as vec![0; 256]
        dfa.state_count = STATES;
        dfa.class_count = CLASSES;

        // Byte classes for the two byte values the input can take are symbolic
        // (may even be >= class_count, exercising the idx bounds guard).
        dfa.byte_class[0] = kani::any();
        dfa.byte_class[1] = kani::any();

        // Symbolic transition table (STATES*CLASSES) and accept tokens (STATES).
        // Transition targets may point anywhere (>= state_count is guarded).
        for _ in 0..(STATES as usize * CLASSES as usize) {
            dfa.transitions.push(kani::any());
        }
        for _ in 0..(STATES as usize) {
            dfa.accept_tokens.push(kani::any());
        }

        // Symbolic input over {0,1}, length 0..=MAXIN.
        let mut buf = [0u8; MAXIN];
        for b in buf.iter_mut() {
            *b = kani::any();
            kani::assume(*b <= 1);
        }
        let len: usize = kani::any();
        kani::assume(len <= MAXIN);
        let input = &buf[..len];

        // Kani checks panic/overflow/OOB automatically; assert the returned
        // match length never exceeds the input.
        if let Some(m) = dfa.run(input) {
            assert!(m.length <= input.len());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{scan_ref, scan_until_escape};

    /// The reference agrees with the examples of docs/semantics.ja.md 4.4, and differs from "the
    /// first close not preceded by the escape" where closes overlap.
    #[test]
    fn scan_ref_follows_the_definition() {
        assert_eq!(scan_ref(b"it''s'", b"'", b"''"), (true, 5));
        assert_eq!(scan_ref(b"a\\\"b\"", b"\"", b"\\\""), (true, 4));
        assert_eq!(scan_ref(b"baaa", b"aa", b"baa"), (false, 4));
        assert_eq!(scan_until_escape(b"baaa", b"aa", b"baa"), (false, 4));
    }

    use super::*;

    /// A table built by hand with fewer accept entries than states, or a byte class past
    /// class_count, ends the run instead of panicking or reading another state's row.
    #[test]
    fn test_malformed_table_does_not_panic() {
        let mut dfa = DfaTable::new();
        dfa.state_count = 3;
        dfa.class_count = 2;
        dfa.byte_class[b'a' as usize] = 1;
        dfa.byte_class[b'b' as usize] = 5;
        dfa.transitions = vec![0, 0, 0, 2, 0, 2];
        dfa.accept_tokens = vec![DFA_NO_ACCEPT];
        assert!(dfa.run(b"aa").is_none());

        dfa.accept_tokens = vec![DFA_NO_ACCEPT, DFA_NO_ACCEPT, 8];
        assert_eq!(dfa.run(b"aab").map(|m| m.length), Some(2));
    }

    #[test]
    fn test_scan_until_single_byte() {
        assert_eq!(scan_until(b"hello world", b" "), 5);
        assert_eq!(scan_until(b"hello", b" "), 5);
        assert_eq!(scan_until(b" hello", b" "), 0);
    }

    #[test]
    fn test_scan_until_multi_byte() {
        assert_eq!(scan_until(b"hello-->world", b"-->"), 5);
        assert_eq!(scan_until(b"-->world", b"-->"), 0);
        assert_eq!(scan_until(b"hello world", b"-->"), 11);
    }

    #[test]
    fn test_match_literal() {
        assert!(match_literal(b"hello world", b"hello"));
        assert!(!match_literal(b"hello world", b"world"));
        assert!(!match_literal(b"hi", b"hello"));
    }

    #[test]
    fn test_scan_until_escape() {
        // Without escape - finds delimiter at position 5
        assert_eq!(
            scan_until_escape(b"hello\"world", b"\"", b"\\\""),
            (true, 5)
        );
        // With escape - escape starts at position 5, skips past it, finds real delimiter at 12
        assert_eq!(
            scan_until_escape(b"hello\\\"world\"end", b"\"", b"\\\""),
            (true, 12)
        );
        // No delimiter
        assert_eq!(
            scan_until_escape(b"hello world", b"\"", b"\\\""),
            (false, 11)
        );
        // Multi-byte delimiter with escape
        assert_eq!(
            scan_until_escape(b"hello{[{]}world{[test", b"{[", b"{[{]}"),
            (true, 15)
        );
    }
}
