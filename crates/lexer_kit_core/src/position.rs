//! Line and column of a byte offset in an input.
//!
//! Lines are separated by LF (`\n`); a CR before it belongs to the line it ends. Lines and
//! columns count from 1. A column counts either bytes or UTF-8 characters from the start of
//! the line (`ColumnUnit`).

/// What a column counts from the start of its line.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ColumnUnit {
    /// Bytes: the column of offset `o` is `o - line_start + 1`.
    Byte,
    /// UTF-8 characters: one plus the number of bytes in `[line_start, o)` that are not
    /// continuation bytes (`0x80..=0xBF`). On valid UTF-8, at a character boundary, this is the
    /// number of characters before `o` on its line, plus one.
    Char,
}

/// The characters of `bytes` by the rule of `ColumnUnit::Char`.
fn count_chars(bytes: &[u8]) -> usize {
    bytes.iter().filter(|&&b| b & 0xC0 != 0x80).count()
}

/// The line starts of one input, and where the last character column was found.
///
/// Built once from the input and asked with the same bytes. Offsets past the end are taken as
/// the end, so a question never panics, even with other bytes.
pub struct LineMap {
    /// Offsets where lines start: 0, then one past each LF.
    line_starts: Vec<usize>,
    /// The last `Char` answer, as (offset, line index, column). A later offset on the same line
    /// counts on from it, so reading the tokens of a long line in order takes linear time; an
    /// earlier one nearer to it than to the line start counts back from it.
    cursor: Option<(usize, usize, usize)>,
}

impl LineMap {
    pub fn new(bytes: &[u8]) -> Self {
        let mut line_starts = vec![0];
        line_starts.extend(
            bytes
                .iter()
                .enumerate()
                .filter(|&(_, &b)| b == b'\n')
                .map(|(i, _)| i + 1),
        );
        Self {
            line_starts,
            cursor: None,
        }
    }

    /// Bytes this map holds on the heap.
    pub fn heap_bytes(&self) -> usize {
        self.line_starts.capacity() * std::mem::size_of::<usize>()
    }

    /// The (line, column) of `offset` in `bytes`, both from 1.
    pub fn line_col(&mut self, bytes: &[u8], offset: usize, unit: ColumnUnit) -> (usize, usize) {
        let offset = offset.min(bytes.len());
        // `line_starts[0]` is 0, so at least one start is at or before `offset`.
        let index = self.line_starts.partition_point(|&s| s <= offset) - 1;
        let line_start = self.line_starts[index];
        let column = match unit {
            ColumnUnit::Byte => offset - line_start + 1,
            ColumnUnit::Char => {
                let column = match self.cursor {
                    Some((at, line, column))
                        if line == index && line_start <= at && at <= offset =>
                    {
                        column + count_chars(&bytes[at..offset])
                    }
                    // Back on the same line, nearer the cursor than the line start (a lookahead
                    // asked before the current token): counts down from the cursor. Saturating,
                    // so other bytes give a wrong column but no panic.
                    Some((at, line, column))
                        if line == index
                            && offset < at
                            && at <= bytes.len()
                            && at - offset < offset - line_start =>
                    {
                        column
                            .saturating_sub(count_chars(&bytes[offset..at]))
                            .max(1)
                    }
                    _ => count_chars(&bytes[line_start..offset]) + 1,
                };
                self.cursor = Some((offset, index, column));
                column
            }
        };
        (index + 1, column)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(input: &str, offset: usize, unit: ColumnUnit) -> (usize, usize) {
        LineMap::new(input.as_bytes()).line_col(input.as_bytes(), offset, unit)
    }

    #[test]
    fn byte_columns() {
        assert_eq!(at("ab\ncd", 0, ColumnUnit::Byte), (1, 1));
        assert_eq!(at("ab\ncd", 2, ColumnUnit::Byte), (1, 3));
        assert_eq!(at("ab\ncd", 3, ColumnUnit::Byte), (2, 1));
        assert_eq!(at("ab\ncd", 5, ColumnUnit::Byte), (2, 3));
        assert_eq!(at("日本\nx", 3, ColumnUnit::Byte), (1, 4));
    }

    #[test]
    fn char_columns() {
        let s = "日本語{[ if ]}\nあx";
        assert_eq!(at(s, 9, ColumnUnit::Char), (1, 4));
        assert_eq!(at(s, 12, ColumnUnit::Char), (1, 7));
        assert_eq!(at(s, s.find('x').unwrap(), ColumnUnit::Char), (2, 2));
    }

    #[test]
    fn crlf_belongs_to_its_line() {
        assert_eq!(at("a\r\nb", 1, ColumnUnit::Byte), (1, 2));
        assert_eq!(at("a\r\nb", 3, ColumnUnit::Char), (2, 1));
    }

    #[test]
    fn end_and_past_end() {
        assert_eq!(at("ab\n", 3, ColumnUnit::Char), (2, 1));
        assert_eq!(at("ab", 99, ColumnUnit::Byte), (1, 3));
        assert_eq!(at("", 0, ColumnUnit::Char), (1, 1));
    }

    #[test]
    fn cursor_agrees_with_a_fresh_count() {
        let s = "αβγ δ\nεζ η θι\n\nκ";
        let bytes = s.as_bytes();
        let mut map = LineMap::new(bytes);
        // Forward, backward and across lines, against a fresh map each time.
        let offsets: Vec<usize> = (0..=bytes.len()).chain((0..=bytes.len()).rev()).collect();
        for o in offsets {
            let fresh = LineMap::new(bytes).line_col(bytes, o, ColumnUnit::Char);
            assert_eq!(
                map.line_col(bytes, o, ColumnUnit::Char),
                fresh,
                "offset {o}"
            );
        }
    }

    #[test]
    fn other_bytes_do_not_panic() {
        let mut map = LineMap::new(b"a\nbcdef");
        assert_eq!(map.line_col(b"a", 5, ColumnUnit::Char), (1, 2));
        assert_eq!(map.line_col(b"", 5, ColumnUnit::Byte), (1, 1));
        // Back from a cursor that other bytes left: no panic either.
        let mut map = LineMap::new(b"abcdefgh");
        map.line_col(b"abcdefgh", 6, ColumnUnit::Char);
        map.line_col(b"abc", 2, ColumnUnit::Char);
        map.line_col("ああああ".as_bytes(), 9, ColumnUnit::Char);
        assert_eq!(map.line_col(b"abcdefghijkl", 8, ColumnUnit::Char).0, 1);
    }

    #[test]
    fn counts_back_to_an_earlier_offset_on_the_line() {
        let s = "αβγδεζηθ x";
        let bytes = s.as_bytes();
        let mut map = LineMap::new(bytes);
        assert_eq!(map.line_col(bytes, 14, ColumnUnit::Char), (1, 8));
        assert_eq!(map.line_col(bytes, 12, ColumnUnit::Char), (1, 7));
        assert_eq!(map.line_col(bytes, 17, ColumnUnit::Char), (1, 10));
    }
}
