//! Ultra GI reflection ranges, adapted from aqu1nex (VODKA #533),
//! Nerr/larp-nerr f73e22b and sov87's larp-rt-ultra.
//! Each frame reset computes reciprocals of the three range lengths.
//! The unused Ultra preset ships with three zero denominators.

pub(super) const BUILD: &str = "b99f876b74d4a77f03af5f878223b27bd647b5c35a79d5decd9f716504239e93";
pub(super) const TABLE: u32 = 0x06b4_d760;
const ROW: usize = 0x100;
pub(super) const SIZE: usize = ROW * 4;
const RANGES: [usize; 3] = [0x80, 0x90, 0xa0];
const SHIPPED: [[f32; 4]; 4] = [
    [0.5, 1.0, 0.5, 0.5],
    [0.75, 1.0, 0.75, 0.75],
    [0.0, 0.25, 0.0, 0.0],
    [1.0; 4],
];

/// Validate all twelve entries before changing the prepared copy. Use the
/// console's Medium ranges without touching Ultra's resolution or ray count.
pub(super) fn repair(table: &mut [u8]) -> bool {
    if table.len() != SIZE {
        return false;
    }
    for (row, expected) in SHIPPED.iter().enumerate() {
        for range in RANGES {
            for (word, value) in expected.iter().enumerate() {
                let at = row * ROW + range + word * 4;
                if table[at..at + 4] != value.to_le_bytes() {
                    return false;
                }
            }
        }
    }
    for range in RANGES {
        let start = ROW + range;
        table.copy_within(start..start + 16, 3 * ROW + range);
    }
    true
}

/// Beer via freyandere, VODKA #5090 (951d0324). Validate all four
/// surface grids before changing any bytes in the loader's private copy.
pub(super) fn full_reflections(table: &mut [u8]) -> bool {
    const GRID: usize = 0x20;
    const HALF: [u8; 12] = [1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0];
    if table.len() != SIZE {
        return false;
    }
    for (level, row) in table.chunks_exact(ROW).enumerate() {
        let expected = if level == 3 { [0; 12] } else { HALF };
        if row[GRID..GRID + 12] != expected {
            return false;
        }
    }
    for row in table.chunks_exact_mut(ROW).take(3) {
        row[GRID..GRID + 12].fill(0);
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> [u8; SIZE] {
        let mut table = [0xa5; SIZE];
        for (row, values) in SHIPPED.iter().enumerate() {
            for range in RANGES {
                for (word, value) in values.iter().enumerate() {
                    let at = row * ROW + range + word * 4;
                    table[at..at + 4].copy_from_slice(&value.to_le_bytes());
                }
            }
        }
        table
    }

    #[test]
    fn full_detail_preserves_gi_and_rejects_partial_matches() {
        let mut table = fixture();
        assert!(repair(&mut table));
        for level in 0..4 {
            for surface in 0..3 {
                let at = level * ROW + 0x20 + surface * 4;
                table[at..at + 4].copy_from_slice(&u32::from(level < 3).to_le_bytes());
            }
        }
        assert!(!full_reflections(&mut table[..SIZE - 1]));
        for level in 0..4 {
            let mut other = table;
            other[level * ROW + 0x28] ^= 1;
            let before = other;
            assert!(!full_reflections(&mut other));
            assert_eq!(other, before);
        }
        let mut expected = table;
        for level in 0..3 {
            for offset in [0x20, 0x24, 0x28] {
                expected[level * ROW + offset] = 0;
            }
        }
        assert!(full_reflections(&mut table));
        assert_eq!(table, expected);
    }

    #[test]
    fn only_the_three_empty_ultra_ranges_change() {
        let mut table = fixture();
        let old = table;
        assert!(repair(&mut table));
        for offset in 0..SIZE {
            let expected = if (0x380..0x3b0).contains(&offset) {
                old[offset - 2 * ROW]
            } else {
                old[offset]
            };
            assert_eq!(table[offset], expected);
        }
        for range in RANGES {
            let at = 3 * ROW + range;
            let read = |i: usize| f32::from_le_bytes(table[i..i + 4].try_into().unwrap());
            assert_eq!((read(at + 4) - read(at)).recip(), 4.0);
        }
        let repaired = table;
        assert!(!repair(&mut table));
        assert_eq!(table, repaired);
    }

    #[test]
    fn unexpected_or_truncated_tables_remain_intact() {
        let mut table = fixture();
        assert!(!repair(&mut table[..SIZE - 1]));
        assert_eq!(table, fixture());
        for row in 0..4 {
            for range in RANGES {
                let mut table = fixture();
                table[row * ROW + range + 15] ^= 0x80;
                let before = table;
                assert!(!repair(&mut table));
                assert_eq!(table, before);
            }
        }
    }
}
